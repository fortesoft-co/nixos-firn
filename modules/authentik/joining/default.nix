# Who can join, and who can sign in: invitations, the inviters, and the
# members-only rule.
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
  inherit (import ../lib.nix { inherit config lib options pkgs; })
    q
    mkBlueprint
    metaApply
    expressionPolicy
    promptField
    lateBinding
    policyBinding
    akServiceProperties
    akPython
    ;

  jn = cfg.joining;
  on = cfg.enable;
  invite = jn.mode == "invite";

  members = "firn_members";
  inviters = "firn_inviters";
  roleName = "firn-inviters";
  prefix = "firn-join";

  # Groups that make their members Authentik admins.
  adminGroups = [ "authentik Admins" ] ++ attrNames (filterAttrs (_: g: g.admin) cfg.groups);

  # An expression policy whose Python is a file here, with the settings in
  # front of it as FIRN.
  policyFile =
    id: name: file: settings:
    expressionPolicy id name (
      "import json\nFIRN = json.loads(${q (builtins.toJSON settings)})\n" + builtins.readFile file
    );

  joinSettings = {
    offered = jn.offeredGroups;
    days = jn.inviteDays;
    inherit members;
  };
  heldSettings = {
    inherit (jn) heldNamesDir;
    held = map toLower (attrNames cfg.users ++ cfg.reservedUsernames);
    reservedPrefixes = map toLower cfg.reservedPrefixes;
    heldEmails = map toLower (filter (e: e != null) (mapAttrsToList (_: u: u.email) cfg.users));
  };

  field = promptField "${prefix}-field";

  # Only members (and Authentik admins) get past the password on the default
  # login. After the password, before MFA, so someone who can't sign in
  # isn't asked to set up a second factor first.
  gateEntries =
    expressionPolicy "access" "firn-access-group" ''
      return request.user.is_superuser or ak_is_group_member(request.user, name=${q members})
    ''
    ++ [
      "  - model: authentik_stages_deny.denystage"
      "    id: pending"
      "    identifiers:"
      "      name: firn-access-pending"
      "    attrs:"
      "      deny_message: ${q jn.notMemberMessage}"
    ]
    ++ lateBinding "pending-binding" "!Find [authentik_flows.flow, [slug, default-authentication-flow]]" "!KeyOf pending" 25
    ++ policyBinding "!KeyOf pending-binding" "!KeyOf access" true;

  joinEntries =
    policyFile "invitation-ok" "${prefix}-invitation" ./scripts/invitation.py joinSettings
    ++ policyFile "details-ok" "${prefix}-details" ./scripts/details.py heldSettings
    ++ policyFile "finished" "${prefix}-finish" ./scripts/finish.py joinSettings
    ++ [
      "  - model: authentik_policies_password.passwordpolicy"
      "    id: password-ok"
      "    identifiers:"
      "      name: ${prefix}-password"
      "    attrs:"
      "      password_field: password"
      "      length_min: ${toString jn.minPasswordLength}"
      "      check_static_rules: true"
      "      check_have_i_been_pwned: false"
      "      check_zxcvbn: false"
      "      error_message: ${q "Use at least ${toString jn.minPasswordLength} characters."}"
    ]
    ++ field "username" "username" "Username" "username" 0 [ ]
    ++ field "name" "name" "Name" "text" 1 [ ]
    ++ field "email" "email" "Email" "email" 2 [ ]
    ++ field "password" "password" "Password" "password" 3 [ ]
    ++ field "password-repeat" "password_repeat" "Password (repeat)" "password" 4 [ ]
    ++ [
      "  - model: authentik_stages_invitation.invitationstage"
      "    id: invitation"
      "    identifiers:"
      "      name: ${prefix}-invitation"
      "    attrs:"
      "      continue_flow_without_invitation: false"
      "  - model: authentik_stages_deny.denystage"
      "    id: refused"
      "    identifiers:"
      "      name: ${prefix}-refused"
      "    attrs:"
      "      deny_message: \"This invitation can't be used.\""
      "  - model: authentik_stages_prompt.promptstage"
      "    id: details"
      "    identifiers:"
      "      name: ${prefix}-details"
      "    attrs:"
      "      fields: [!KeyOf username, !KeyOf name, !KeyOf email, !KeyOf password, !KeyOf password-repeat]"
      "      validation_policies: [!KeyOf details-ok, !KeyOf password-ok]"
      # Always a new account, even for someone signed in who follows a link.
      "  - model: authentik_stages_user_write.userwritestage"
      "    id: write"
      "    identifiers:"
      "      name: ${prefix}-write"
      "    attrs:"
      "      user_creation_mode: always_create"
      "      create_users_as_inactive: false"
      "      create_users_group: null"
      "      user_type: internal"
      "  - model: authentik_stages_deny.denystage"
      "    id: failed"
      "    identifiers:"
      "      name: ${prefix}-failed"
      "    attrs:"
      "      deny_message: \"Your account could not be created. Ask for a new invitation.\""
      "  - model: authentik_stages_user_login.userloginstage"
      "    id: login"
      "    identifiers:"
      "      name: ${prefix}-login"
      "  - model: authentik_flows.flow"
      "    id: flow"
      "    identifiers:"
      "      slug: ${q jn.slug}"
      "    attrs:"
      "      name: ${q jn.title}"
      "      title: ${q jn.title}"
      "      designation: enrollment"
      "      authentication: require_unauthenticated"
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf invitation"
      "      order: 10"
    ]
    ++ lateBinding "refused-binding" "!KeyOf flow" "!KeyOf refused" 15
    ++ policyBinding "!KeyOf refused-binding" "!KeyOf invitation-ok" true
    ++ [
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf details"
      "      order: 20"
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf write"
      "      order: 30"
    ]
    ++ lateBinding "failed-binding" "!KeyOf flow" "!KeyOf failed" 35
    ++ policyBinding "!KeyOf failed-binding" "!KeyOf finished" true
    # With MFA enforced, the new person sets up a second factor before
    # they're signed in: the same stage the login uses.
    ++ optionals cfg.mfa.enforce [
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !Find [authentik_stages_authenticator_validate.authenticatorvalidatestage, [name, default-authentication-mfa-validation]]"
      "      order: 40"
    ]
    ++ [
      "  - model: authentik_flows.flowstagebinding"
      "    identifiers:"
      "      target: !KeyOf flow"
      "      stage: !KeyOf login"
      "      order: 50"
    ];

  joiningBlueprint = mkBlueprint "firn-joining" (
    metaApply "Default - Authentication flow"
    ++ optionals (invite && cfg.mfa.enforce) (metaApply "firn-mfa")
    ++ gateEntries
    ++ optionals invite joinEntries
  );

  joiningConfig = builtins.toJSON {
    inherit (jn) mode slug;
    days = jn.inviteDays;
    inherit inviters prefix;
    mfa = cfg.mfa.enforce;
    # recovery.nix's flow.
    recoverySlug = "firn-recovery";
    role = roleName;
    permissions = optionals invite [
      "authentik_rbac.access_admin_interface"
      "authentik_stages_invitation.add_invitation"
      "authentik_stages_invitation.view_invitation"
      "authentik_stages_invitation.delete_invitation"
    ];
  };

  # Declared people who can't get past the members-only rule.
  locked = attrNames (
    filterAttrs (
      _: u:
      (!u.builtIn || u.passwordFile != null)
      && !(elem members u.groups)
      && !(any (g: elem g adminGroups) u.groups)
    ) cfg.users
  );
in
{
  options.services.firn.authentik.joining = {
    mode = mkOption {
      type = types.enum [
        "closed"
        "invite"
      ];
      default = "invite";
      description = ''
        How people get an account, besides being declared in `users`:

        - `invite`: Authentik admins, and people in the group `firn_inviters`,
          create invitations in the admin interface (Directory → Invitations,
          flow `slug`) and send the link. Each works once, for at most
          `inviteDays`. Following it, the person picks a username, name,
          email and password, gets a permanent ID, and joins `firn_members` and the
          invitation's groups (only from `offeredGroups`). With MFA enforced
          they set up a second factor right away.
        - `closed`: only admins add people. The join flow and every
          invitation are removed.

        Either way, only `firn_members` and Authentik admins can sign in: a
        declared person needs `firn_members` in their groups (the build warns
        about one who doesn't).
      '';
    };

    offeredGroups = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "git-users" ];
      description = ''
        Groups an invitation may give, besides `firn_members`: its fixed data
        `{"groups": ["git-users"]}`. Each must be declared in `groups`, and
        none may be an admin group. An invitation giving any other group, or
        setting anything but `username`, `name`, `email` and `groups`, is
        refused when it's used.
      '';
    };

    inviteDays = mkOption {
      type = types.ints.positive;
      default = 14;
      description = ''
        Longest an invitation stays valid. One made longer, or not single
        use, is changed to this within minutes, and refused if it's used
        before then.
      '';
    };

    minPasswordLength = mkOption {
      type = types.ints.positive;
      default = 12;
      description = "Shortest password someone joining may choose.";
    };

    slug = mkOption {
      type = types.str;
      default = "join";
      description = "Slug of the join flow: invitation links go to `/if/flow/<slug>/`.";
    };

    title = mkOption {
      type = types.str;
      default = "Create your account";
      description = "Heading of the join flow.";
    };

    heldNamesDir = mkOption {
      type = types.str;
      default = "/run/firn-held-names";
      readOnly = true;
      description = ''
        Directory where apps list the usernames they still have accounts
        under, one file per app, one name per line (services.firn.appAccess
        writes them; files starting with a dot are skipped). Someone joining
        can't take those names, so a newcomer can't inherit someone's old
        account in an app. A name is free once every app has let go of it:
        delete the old account in the app.
      '';
    };

    notMemberMessage = mkOption {
      type = types.str;
      default = "This account can't sign in yet. Ask an admin to let you in.";
      description = "Shown to someone outside `firn_members` who signs in with the right password.";
    };
  };

  config = mkIf on (mkMerge [
    {
      services.firn.authentik.shipped.groups.${members}.gidNumber = 29001;
      services.firn.authentik.shipped.groups.${inviters}.gidNumber = 29002;
      services.firn.authentik.ownRoles = [ roleName ];
      services.firn.authentik.generatedBlueprints."firn-joining.yaml" = joiningBlueprint;

      assertions = [
        {
          assertion = !cfg.groups.${members}.admin;
          message = "services.firn.authentik.groups.${members}: everyone who joins is in it, so it can't make them admins.";
        }
        {
          assertion = all (g: cfg.groups ? ${g}) jn.offeredGroups;
          message = "services.firn.authentik.joining.offeredGroups: ${
            concatStringsSep ", " (filter (g: !(cfg.groups ? ${g})) jn.offeredGroups)
          } not declared in services.firn.authentik.groups.";
        }
        {
          assertion = !(any (g: elem g adminGroups) jn.offeredGroups);
          message = "services.firn.authentik.joining.offeredGroups: ${
            concatStringsSep ", " (filter (g: elem g adminGroups) jn.offeredGroups)
          } makes its members admins; an invitation can't give that.";
        }
      ];

      warnings = optional (locked != [ ]) (
        "services.firn.authentik.users: ${concatStringsSep ", " locked} can't sign in: only ${members}"
        + " and admins can. Add \"${members}\" to their groups if they should."
      );

      systemd.services.firn-joining = {
        description = "Apply who can join and invite to Authentik";
        after = [
          "authentik-migrate.service"
          "authentik-worker.service"
          "firn-users.service"
        ];
        wants = [
          "authentik-migrate.service"
          "firn-users.service"
        ];
        wantedBy = [ "multi-user.target" ];
        environment.FIRN_JOINING = joiningConfig;
        serviceConfig = akServiceProperties // {
          Type = "oneshot";
          ExecStart = akPython ./scripts/joining.py;
          WorkingDirectory = "/var/lib/authentik";
          TimeoutStartSec = 300;
        };
      };
      systemd.timers.firn-joining = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitInactiveSec = "5min";
        };
      };
    }
  ]);
}
