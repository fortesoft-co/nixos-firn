# People and groups over LDAP, for apps (and hosts) that only speak LDAP:
# Authentik's LDAP outpost with one provider, its own sign-in flow, and the
# accounts that may search everyone.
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
  ld = cfg.ldap;
  inherit (import ../../../lib/types.nix { inherit lib; }) secretPath;
  inherit (import ../lib.nix { inherit config lib options pkgs; })
    q
    mkBlueprint
    metaApply
    expressionPolicy
    lateBinding
    policyBinding
    akServiceProperties
    akPython
    ;

  slug = "firn-ldap";
  role = "firn-ldap-search";
  members = "firn_members";
  search = q ld.searchAccounts;

  # The sign-in an LDAP bind runs: username, password, the members-only rule
  # (search accounts are exempt), and with MFA enforced a code appended to
  # the password (search accounts are exempt). Nothing a browser needs.
  flowEntries =
    expressionPolicy "may-bind" "${slug}-access" ''
      user = request.user
      return user.is_superuser or user.username in ${search} or ak_is_group_member(user, name=${q members})
    ''
    ++ expressionPolicy "needs-code" "${slug}-needs-code" ''
      return request.user.username not in ${search}
    ''
    ++ [
      "  - model: authentik_stages_identification.identificationstage"
      "    id: identify"
      "    identifiers:"
      "      name: ${slug}-identification"
      "    attrs:"
      "      user_fields: [username]"
      "  - model: authentik_stages_password.passwordstage"
      "    id: password"
      "    identifiers:"
      "      name: ${slug}-password"
      "    attrs:"
      "      backends: [authentik.core.auth.InbuiltBackend]"
      "  - model: authentik_stages_deny.denystage"
      "    id: not-member"
      "    identifiers:"
      "      name: ${slug}-not-member"
      "    attrs:"
      "      deny_message: \"This account can't sign in over LDAP.\""
      "  - model: authentik_stages_user_login.userloginstage"
      "    id: login"
      "    identifiers:"
      "      name: ${slug}-login"
      "  - model: authentik_flows.flow"
      "    id: flow"
      "    identifiers:"
      "      slug: ${slug}"
      "    attrs:"
      "      name: \"LDAP sign-in\""
      "      title: \"LDAP sign-in\""
      "      designation: authentication"
      "      authentication: none"
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf identify"
      "      order: 10"
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf password"
      "      order: 20"
    ]
    ++ lateBinding "not-member-binding" "!KeyOf flow" "!KeyOf not-member" 25
    ++ policyBinding "!KeyOf not-member-binding" "!KeyOf may-bind" true
    ++ optionals cfg.mfa.enforce (
      [
        # Codes only: an LDAP bind carries nothing else.
        "  - model: authentik_stages_authenticator_validate.authenticatorvalidatestage"
        "    id: code"
        "    identifiers:"
        "      name: ${slug}-code"
        "    attrs:"
        "      device_classes: [totp, static]"
        "      not_configured_action: deny"
      ]
      ++ lateBinding "code-binding" "!KeyOf flow" "!KeyOf code" 30
      ++ policyBinding "!KeyOf code-binding" "!KeyOf needs-code" false
    )
    ++ [
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf login"
      "      order: 40"
    ];

  # The provider, its application (who may bind: the groups and the search
  # accounts), and the outpost serving it.
  providerEntries = [
    "  - model: authentik_flows.flow"
    "    id: invalidation"
    "    identifiers:"
    "      slug: default-invalidation-flow"
    "    state: present"
    "    attrs: {}"
    "  - model: authentik_providers_ldap.ldapprovider"
    "    id: provider"
    "    identifiers:"
    "      name: ${slug}"
    "    attrs:"
    "      name: ${slug}"
    "      authorization_flow: !KeyOf flow"
    "      invalidation_flow: !KeyOf invalidation"
    "      base_dn: ${q ld.baseDn}"
    "      bind_mode: direct"
    "      search_mode: direct"
    "      mfa_support: ${boolToString cfg.mfa.enforce}"
    "  - model: authentik_core.application"
    "    id: app"
    "    identifiers:"
    "      slug: ${slug}"
    "    attrs:"
    "      name: LDAP"
    "      provider: !KeyOf provider"
    "      policy_engine_mode: any"
  ]
  ++ concatLists (
    imap0 (i: g: [
      "  - model: authentik_policies.policybinding"
      "    identifiers:"
      "      target: !KeyOf app"
      "      group: !Find [authentik_core.group, [name, ${q g}]]"
      "    attrs:"
      "      order: ${toString i}"
    ]) ld.groups
  )
  ++ concatLists (
    imap0 (i: u: [
      "  - model: authentik_policies.policybinding"
      "    identifiers:"
      "      target: !KeyOf app"
      "      user: !Find [authentik_core.user, [username, ${q u}]]"
      "    attrs:"
      "      order: ${toString (100 + i)}"
    ]) ld.searchAccounts
  )
  ++ [
    "  - model: authentik_outposts.outpost"
    "    identifiers:"
    "      name: \"authentik Embedded LDAP\""
    "    attrs:"
    "      type: ldap"
    "      providers: [!KeyOf provider]"
  ];

  ldapBlueprint = mkBlueprint slug (
    optionals cfg.mfa.enforce (metaApply "firn-mfa") ++ flowEntries ++ providerEntries
  );

  isLocal =
    l: hasPrefix "127.0.0.1:" l || hasPrefix "[::1]:" l || hasPrefix "localhost:" l;
in
{
  options.services.firn.authentik.ldap = {
    enable = mkEnableOption ''
      people and groups over LDAP, through Authentik's LDAP outpost, for apps
      and hosts that only speak LDAP. Everyone appears with their uid number
      (see `users.<name>.uidNumber`)'';

    baseDn = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "dc=example,dc=com";
      description = ''
        Where people and groups are found: `ou=users,<baseDn>` and
        `ou=groups,<baseDn>`. Required.
      '';
    };

    groups = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "files" ];
      description = ''
        Declared groups whose members may bind as themselves, with their own
        password (and, with `mfa.enforce`, their authenticator code after a
        `;`: `password;123456`). Only `firn_members` and admins get through,
        and someone with only a passkey can't. Empty: nobody binds as
        themselves, which is all an app that only looks people up needs.
      '';
    };

    searchAccounts = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "ldap-search" ];
      description = ''
        Built-in accounts (`users.<name>.builtIn`) that bind to look up
        everyone: apps and hosts reading people and groups. They see every
        person and group, need no `firn_members` and no second factor, and are
        the only accounts with that right (the role `firn-ldap-search`,
        set back if changed in Authentik). With `mfa.enforce`, their
        password must not contain `;`.
      '';
    };

    listen = mkOption {
      type = types.str;
      default = "127.0.0.1:3389";
      description = ''
        Address and port the LDAP outpost listens on. Only this host: a
        bind sends the password unencrypted.
      '';
    };

    tokenKeyFile = mkOption {
      type = types.nullOr secretPath;
      default = null;
      description = ''
        File with the LDAP outpost's token, read at runtime (`openssl rand
        -hex 32` makes one). Required. It's set as the outpost's token in
        Authentik on every start, so it survives a rebuilt database.
      '';
    };
  };

  config = mkIf (cfg.enable && ld.enable) {
    assertions = [
      {
        assertion = ld.baseDn != null;
        message = "services.firn.authentik.ldap.baseDn is required, e.g. \"dc=example,dc=com\".";
      }
      {
        assertion = ld.tokenKeyFile != null;
        message = "services.firn.authentik.ldap.tokenKeyFile is required (`openssl rand -hex 32` makes one).";
      }
      {
        assertion = ld.groups != [ ] || ld.searchAccounts != [ ];
        message = "services.firn.authentik.ldap: neither groups nor searchAccounts is set, so nobody could bind.";
      }
      {
        assertion = isLocal ld.listen;
        message = "services.firn.authentik.ldap.listen: ${ld.listen} isn't this host only (127.0.0.1, [::1] or localhost). A bind sends the password unencrypted.";
      }
      {
        assertion = all (g: cfg.groups ? ${g}) ld.groups;
        message = "services.firn.authentik.ldap.groups: ${
          concatStringsSep ", " (filter (g: !(cfg.groups ? ${g})) ld.groups)
        } not declared in services.firn.authentik.groups.";
      }
    ]
    ++ map (a: {
      assertion = cfg.users ? ${a} && cfg.users.${a}.builtIn && cfg.users.${a}.passwordFile != null;
      message = "services.firn.authentik.ldap.searchAccounts: ${a} needs to be a built-in account with a passwordFile (services.firn.authentik.users.${a}).";
    }) ld.searchAccounts;

    services.firn.authentik.generatedBlueprints."${slug}.yaml" = ldapBlueprint;
    services.firn.authentik.ownRoles = [ role ];

    # The search role: exactly `search_full_directory` on the provider, held
    # by exactly the search accounts. Also takes the code stage out of the
    # flow once MFA isn't enforced (blueprints only add).
    systemd.services.firn-ldap = {
      description = "Apply who may search over LDAP to Authentik";
      after = [
        "authentik-migrate.service"
        "authentik-worker.service"
        "firn-authentik-gate-groups.service"
        "firn-users.service"
      ];
      wants = [
        "authentik-migrate.service"
        "firn-authentik-gate-groups.service"
        "firn-users.service"
      ];
      wantedBy = [ "multi-user.target" ];
      environment.FIRN_LDAP = builtins.toJSON {
        inherit slug role;
        inherit (ld) searchAccounts;
        mfa = cfg.mfa.enforce;
      };
      serviceConfig = akServiceProperties // {
        Type = "oneshot";
        ExecStart = akPython ./scripts/ldap.py;
        WorkingDirectory = "/var/lib/authentik";
        TimeoutStartSec = 300;
      };
    };
    systemd.timers.firn-ldap = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "5min";
        OnUnitInactiveSec = "5min";
      };
    };
  };
}
