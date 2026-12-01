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
  inherit (import ../../lib/types.nix { inherit lib; }) secretPath;
  inherit (import ./common.nix { inherit config lib options pkgs; })
    mkBlueprint
    akOptions
    managePy
    ;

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

  # Generates the shell script to overwrite one OAuth2 provider's
  # client_secret with the declared value (`manage.py shell` in a transient
  # unit as the authentik user). The provider row itself comes from a
  # blueprint (or the UI) — this poll-waits for it to appear (worker applies
  # blueprints asynchronously after boot), then overwrites the secret if it
  # differs. client_secret is a plain CharField in authentik (no hashing /
  # column encryption), so the ORM write is authoritative. Idempotent + safe
  # to re-run on every boot.
  mkProviderSecretSetup = name: secretPath: ''
    ${config.systemd.package}/bin/systemd-run --wait --pipe --collect \
      ${concatStringsSep " \\\n      " akOptions} \
      --setenv PROVIDER_NAME="${name}" \
      --property LoadCredential=secret:${secretPath} \
      --working-directory /var/lib/authentik \
      -- ${managePy} shell -c '
import os
import time
from authentik.providers.oauth2.models import OAuth2Provider

name = os.environ["PROVIDER_NAME"]
secret = open(os.environ["CREDENTIALS_DIRECTORY"] + "/secret").read().rstrip("\n")

provider = None
for _ in range(90):
    try:
        provider = OAuth2Provider.objects.get(name=name)
        break
    except OAuth2Provider.DoesNotExist:
        time.sleep(2)

if provider is None:
    raise SystemExit(
        f"OAuth2Provider {name!r} did not exist after 180s (blueprint not applied?)"
    )

if provider.client_secret == secret:
    print(f"provider {name}: client_secret already in sync")
else:
    provider.client_secret = secret
    provider.save(update_fields=["client_secret"])
    print(f"provider {name}: client_secret overwritten")
'
  '';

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
      # The directory ID when the user has one (directorySource.idAttribute),
      # Authentik's hashed ID otherwise: user_upn falls back to it.
      ++ optional (ds.idAttribute != null) "      sub_mode: user_upn"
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
                description = "Display name of the application in Authentik's launcher.";
              };
              clientId = mkOption {
                type = types.str;
                default = name;
                description = "OAuth2 client ID the app presents.";
              };
              clientSecretFile = mkOption {
                type = secretPath;
                description = ''
                  Runtime path to a file holding the client secret, readable
                  by root. authentik-provider-secret-setup sets it on the
                  provider, getting it as a systemd credential; the app
                  reads the same file.
                '';
              };
              redirectUris = mkOption {
                type = types.nonEmptyListOf types.str;
                description = "Allowed redirect URIs, matched exactly.";
              };
              launchUrl = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "URL the app launcher opens.";
              };
              groups = mkOption {
                type = types.listOf types.str;
                default = [ ];
                example = [ "git-users" ];
                description = ''
                  Groups allowed to use the application; members of any of
                  them pass. Empty = every user. Groups declared in
                  services.firn.directory are waited for, until the sync
                  brings them; any other must exist in Authentik.
                '';
              };
            };
          }
        )
      );
      default = { };
      description = ''
        OIDC applications, keyed by slug. Each gets a confidential OAuth2
        provider (scopes openid, email, profile; signed with Authentik's
        self-signed key) and an Application, through a generated blueprint,
        and its client secret is kept equal to clientSecretFile. The issuer
        is <url>/application/o/<slug>/, and the app reads clientSecretFile
        too; for an app on another host, hand it the same secret there.
      '';
    };

    providerSecrets = mkOption {
      type = types.attrsOf secretPath;
      default = { };
      description = ''
        OAuth2 provider client secrets to enforce, keyed by provider NAME —
        each value is the runtime path of a file holding the raw client secret.
        A boot-time oneshot (authentik-provider-secret-setup) waits for the
        provider to exist (declare it via services.firn.authentik.blueprints, or make
        it in the UI) and overwrites its client_secret with the file's value
        — the outpost-token pattern: the file is the single source of
        truth for authentik AND the consumer app, so no UI copy step exists.
        Consumer units should order after
        authentik-provider-secret-setup.service.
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
        script = concatStringsSep "\n" (
          # The option value is the runtime path of the raw secret; a path to
          # ciphertext would make systemd-run reject the multi-line env
          # assignment ("Cannot assign environment variable PROVIDER_SECRET=...").
          mapAttrsToList mkProviderSecretSetup effectiveProviderSecrets
        );
      };
    })
  ]);
}
