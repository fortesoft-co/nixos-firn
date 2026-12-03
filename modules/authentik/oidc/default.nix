# Apps that sign in through OIDC: their blueprint, and their client secrets
# kept as in the files.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.firn.authentik;
  ds = cfg.directorySource;
  inherit (import ../../../lib/types.nix { inherit lib; }) secretPath;
  inherit (import ../lib.nix { inherit config lib options pkgs; })
    mkBlueprint
    akRun
    expressionPolicy
    policyBinding
    ;

  # Apps get the person's ID (the attribute upn) as their user ID: the
  # declared one, or the one firn gives everyone else. Authentik's own
  # hashed ID otherwise (the directory's people when it has no ID for them).
  upnSubject = !ds.enable || ds.idAttribute != null;

  # Someone made in Authentik's UI has no ID until firn-users gives one;
  # signing in to an app gives it right away, so the app never sees another.
  giveId =
    expressionPolicy "give-id" "firn-give-id" ''
      import uuid
      user = request.user
      attributes = getattr(user, "attributes", None)
      if attributes is not None and getattr(user, "pk", None) and not attributes.get("upn"):
          attributes["upn"] = str(uuid.uuid4())
          user.save(update_fields=["attributes"])
          ak_logger.info("firn: ID given at sign-in", user=user.username)
      return True
    ''
    ++ policyBinding "!KeyOf auth-flow" "!KeyOf give-id" false;

  # OAuth2 provider client secrets (providerSecrets): name → runtime file. The
  # authentik-provider-secret-setup oneshot waits for the provider (created
  # by a blueprint or manually) and overwrites its client_secret with the
  # declared value — the outpost-token pattern for OAuth2 clients: the file
  # is the single source of truth for BOTH authentik and the consumer.
  # oidcClients contribute their secrets here too, keyed by provider name
  # (the slug).
  effectiveProviderSecrets =
    cfg.providerSecrets // mapAttrs (_: c: c.clientSecretFile) cfg.oidcClients;

  hasProviderSecrets = effectiveProviderSecrets != { };

  hasOidcClients = cfg.oidcClients != { };

  providerSecretSetup =
    name: secretFile:
    akRun {
      script = ./scripts/provider-secret-setup.py;
      inherit secretFile;
      environment.PROVIDER_NAME = name;
    };

  # Auto-generated blueprint for the OIDC client registry: a confidential
  # OAuth2Provider (authorization code + refresh token grants) + Application
  # per client, plus a policy binding per
  # allowed group. Raw YAML for the !KeyOf/!Find tags. The client secret is
  # not in it (store paths are world-readable): authentik generates one on
  # create and authentik-provider-secret-setup replaces it from the file.
  findScope = scope:
    "!Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-${scope}]]";

  oidcClientsBlueprint = mkBlueprint "firn-oidc-clients" (
    [
      "  - model: authentik_flows.flow"
      "    id: auth-flow"
      "    identifiers:"
      "      slug: default-provider-authorization-implicit-consent"
      "    state: present"
      "    attrs: {}"
      "  - model: authentik_flows.flow"
      "    id: inv-flow"
      "    identifiers:"
      "      slug: default-provider-invalidation-flow"
      "    state: present"
      "    attrs: {}"
    ]
    ++ optionals (!ds.enable) giveId
    ++ flatten (
      mapAttrsToList (slug: c: [
        "  - model: authentik_providers_oauth2.oauth2provider"
        "    id: oidc-provider-${slug}"
        "    identifiers:"
        "      name: ${builtins.toJSON slug}"
        "    state: present"
        "    attrs:"
        "      name: ${builtins.toJSON slug}"
        "      client_type: confidential"
        # Blueprint-made providers start with none allowed.
        "      grant_types: [authorization_code, refresh_token]"
        "      client_id: ${builtins.toJSON c.clientId}"
      ]
      ++ optional upnSubject "      sub_mode: user_upn"
      ++ [
        "      authorization_flow: !KeyOf auth-flow"
        "      invalidation_flow: !KeyOf inv-flow"
        "      signing_key: !Find [authentik_crypto.certificatekeypair, [name, \"authentik Self-signed Certificate\"]]"
        "      redirect_uris:"
      ]
      ++ concatMap (u: [
        "        - matching_mode: strict"
        "          url: ${builtins.toJSON u}"
      ]) c.redirectUris
      ++ [ "      property_mappings:" ]
      ++ map (scope: "        - ${findScope scope}") [ "openid" "email" "profile" ]
      ++ [
        "  - model: authentik_core.application"
        "    id: oidc-app-${slug}"
        "    identifiers:"
        "      slug: ${builtins.toJSON slug}"
        "    state: present"
        "    attrs:"
        "      name: ${builtins.toJSON c.name}"
        "      provider: !KeyOf oidc-provider-${slug}"
        "      policy_engine_mode: any"
      ]
      ++ optional (c.launchUrl != null) "      meta_launch_url: ${builtins.toJSON c.launchUrl}"
      ++ concatLists (imap0 (i: g: [
        "  - model: authentik_policies.policybinding"
        "    identifiers:"
        "      target: !KeyOf oidc-app-${slug}"
        "      group: !Find [authentik_core.group, [name, ${builtins.toJSON g}]]"
        "    state: present"
        "    attrs:"
        "      order: ${toString i}"
      ]) c.groups)
      ) cfg.oidcClients
    )
  );
in
{
  options.services.firn.authentik = {
    oidcClients = mkOption {
      type = types.attrsOf (
        types.submodule (
          { name, ... }:
          {
            options = {
              name = mkOption {
                type = types.str;
                default = name;
                description = ''
                  Name shown in the app launcher.
                '';
              };
              clientId = mkOption {
                type = types.str;
                default = name;
                description = ''
                  Client ID the app sends.
                '';
              };
              clientSecretFile = mkOption {
                type = secretPath;
                description = ''
                  File with the client secret, read at runtime. It's set on the provider in
                  Authentik on every start; the app reads the same file.
                '';
              };
              redirectUris = mkOption {
                type = types.nonEmptyListOf types.str;
                description = ''
                  Addresses Authentik may send people back to after signing in, matched
                  exactly.
                '';
              };
              launchUrl = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = ''
                  What the app launcher opens.
                '';
              };
              groups = mkOption {
                type = types.listOf types.str;
                default = [ ];
                example = [ "git-users" ];
                description = ''
                  Groups allowed to use the app: a member of any of them passes. Empty =
                  everyone who can sign in. Groups firn declares are waited for until they
                  exist; any other must already exist in Authentik.
                '';
              };
            };
          }
        )
      );
      default = { };
      description = ''
        Apps that sign people in with OIDC, keyed by slug. Each gets a provider
        and an application in Authentik, kept as declared here. The app's issuer is
        `<url>/application/o/<slug>/`. Its client secret is the one in
        `clientSecretFile`, which the app reads too; for an app on another host,
        give it the same secret there.
      '';
    };

    providerSecrets = mkOption {
      type = types.attrsOf secretPath;
      default = { };
      description = ''
        Client secrets for OAuth2 providers made another way (your own
        `blueprints`, or the admin interface), keyed by provider name: a file each,
        read at runtime. On every start, firn waits for the provider and sets its
        secret to the file's, so the app and Authentik read the same file. Start
        the app after `authentik-provider-secret-setup.service`.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      assertions = [
        {
          assertion = intersectLists (attrNames cfg.oidcClients) (attrNames cfg.apps ++ attrNames cfg.providerSecrets) == [ ];
          message = "services.firn.authentik.oidcClients: slugs must not reuse a name from services.firn.authentik.apps or providerSecrets (provider names are unique).";
        }
        {
          assertion = !hasOidcClients || cfg.url != null;
          message = "services.firn.authentik.oidcClients needs services.firn.authentik.url (the base URL clients reach Authentik at); it defaults only when the admin UI has a local domain.";
        }
      ];
    }

    (mkIf hasOidcClients {
      services.firn.authentik.generatedBlueprints."firn-oidc-clients.yaml" = oidcClientsBlueprint;
    })

    # ── Provider client secret sync ─────────────────────────────────────────
    # Overwrite OAuth2Provider.client_secret from secret files (providerSecrets).
    # Poll-waits for the provider (blueprints apply via the worker
    # asynchronously after boot); consumer units order after this unit.
    (mkIf hasProviderSecrets {
      systemd.services.authentik-provider-secret-setup = {
        description = "Sync declarative OAuth2 provider client secrets from secret files";
        after = [ "authentik-migrate.service" "authentik-worker.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = 300;
        };
        path = [ pkgs.coreutils ];
        script = concatStrings (mapAttrsToList providerSecretSetup effectiveProviderSecrets);
      };
    })
  ]);
}
