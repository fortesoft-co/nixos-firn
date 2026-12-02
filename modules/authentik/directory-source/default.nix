# Users and groups from an LDAP directory.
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
  inherit (import ../../../lib/types.nix { inherit lib; }) secretPath;
  inherit (import ../lib.nix { inherit config lib options pkgs; })
    directoryDeclared
    hasDirectory
    q
    mkBlueprint
    akOptions
    managePy
    ;

  # LDAP source for the directory: a blueprint for the source itself (raw
  # YAML for the !Find tags) plus a oneshot that stores the bind password,
  # which must not sit in a store-path blueprint, and queues a first sync.
  ds = cfg.directorySource;
  bindDn = "uid=${ds.bindUser},ou=people,${ds.baseDn}";

  findLdapMapping =
    m: "!Find [authentik_sources_ldap.ldapsourcepropertymapping, [managed, goauthentik.io/sources/ldap/${m}]]";

  directorySourceBlueprint = mkBlueprint "firn-directory-source" (
      optionals (ds.idAttribute != null) (
        [
          # Stores the directory account's permanent ID as the user's "upn"
          # attribute, which OIDC clients send as sub (sub_mode user_upn).
          "  - model: authentik_sources_ldap.ldapsourcepropertymapping"
          "    id: directory-id"
          "    identifiers:"
          "      name: \"firn: directory ID\""
          "    state: present"
          "    attrs:"
          "      name: \"firn: directory ID\""
          "      expression: |"
        ]
        ++ map (l: "        ${l}") [
          "wanted = ${q (toLower ds.idAttribute)}"
          "value = next((v for k, v in ldap.items() if k.lower() == wanted), None)"
          "if isinstance(value, (list, tuple)):"
          "    value = value[0] if value else None"
          "if not value:"
          "    return {}"
          "return {\"attributes\": {\"upn\": str(value)}}"
        ]
      )
      ++ [
        "  - model: authentik_sources_ldap.ldapsource"
        "    identifiers:"
        "      slug: ${q ds.slug}"
        "    state: present"
        "    attrs:"
        "      name: ${q ds.name}"
        "      enabled: true"
        "      server_uri: ${q ds.url}"
        "      bind_cn: ${q bindDn}"
        "      base_dn: ${q ds.baseDn}"
        "      additional_user_dn: ou=people"
        "      additional_group_dn: ou=groups"
        "      user_object_filter: \"(objectClass=person)\""
        "      group_object_filter: \"(objectClass=groupOfUniqueNames)\""
        "      group_membership_field: member"
        "      object_uniqueness_field: uid"
        "      user_matching_mode: username_link"
        "      group_matching_mode: name_link"
        "      sync_users: true"
        "      sync_groups: true"
        "      sync_users_password: ${boolToString ds.passwordWriteback}"
        "      user_property_mappings:"
      ]
      ++ map (m: "        - ${findLdapMapping m}") [
        "default-dn-path"
        "default-name"
        "default-mail"
        "openldap-uid"
        "openldap-cn"
      ]
      ++ optional (ds.idAttribute != null) "        - !KeyOf directory-id"
      ++ [
        "      group_property_mappings:"
        "        - ${findLdapMapping "openldap-cn"}"
      ]
  );

  # Stores the directory source's bind password (from a credential) once the
  # blueprint has created the source, records the directory connection of
  # users linked by username (directory-adopt.py), then queues a sync so
  # users appear without waiting for the schedule. Idempotent.
  # Output through cat, filed under this unit (see mkDirectoryPrune).
  mkDirectorySourceSetup = ''
    set -o pipefail
    ${config.systemd.package}/bin/systemd-run --wait --pipe --collect \
      ${concatStringsSep " \\\n      " akOptions} \
      --setenv SOURCE_SLUG="${ds.slug}" \
      --property LoadCredential=secret:${ds.bindPasswordFile} \
      --working-directory /var/lib/authentik \
      -- ${managePy} shell -c '
import os
import time
from hashlib import sha512
from authentik.blueprints.models import BlueprintInstance
from authentik.sources.ldap.models import LDAPSource
from authentik.sources.ldap.tasks import ldap_sync

slug = os.environ["SOURCE_SLUG"]
password = open(os.environ["CREDENTIALS_DIRECTORY"] + "/secret").read().rstrip("\n")

source = None
for _ in range(90):
    source = LDAPSource.objects.filter(slug=slug).first()
    if source is not None:
        break
    time.sleep(2)

if source is None:
    raise SystemExit(f"LDAPSource {slug!r} did not exist after 180s (blueprint not applied?)")

if source.bind_password != password:
    source.bind_password = password
    source.save(update_fields=["bind_password"])
    print(f"source {slug}: bind password set")
else:
    print(f"source {slug}: bind password already in sync")

exec(open("${./scripts/directory-adopt.py}").read())

# A sync before the worker has applied a changed blueprint would still use
# the old settings, and the next one is an hour away.
for _ in range(30):
    b = BlueprintInstance.objects.filter(path="firn-directory-source.yaml").first()
    if b and b.status == "successful" and b.last_applied_hash == sha512(b.retrieve().encode()).hexdigest():
        break
    time.sleep(2)
else:
    print("firn-directory-source.yaml not applied after 60s; syncing with what is there")

ldap_sync.send(str(source.pk))
print(f"source {slug}: sync queued")
' 2>&1 | ${pkgs.coreutils}/bin/cat
  '';

  # Publishes directorySource.subjectMap: subject-map.py prints
  # "SUBJECT <old> <new>" lines among the shell's own output; they are
  # collected, sorted and moved into place only when the map changed, so
  # path units watching it fire on real changes. The rest goes to the
  # journal through this unit (see mkDirectoryPrune on why it's piped).
  mkSubjectMap = ''
    set -o pipefail
    map=${ds.subjectMap}
    tmp=$(${pkgs.coreutils}/bin/mktemp "$map.XXXXXX")
    trap '${pkgs.coreutils}/bin/rm -f "$tmp"' EXIT
    ${config.systemd.package}/bin/systemd-run --wait --pipe --collect \
      ${concatStringsSep " \\\n      " akOptions} \
      --setenv SOURCE_SLUG="${ds.slug}" \
      --setenv ID_ATTRIBUTE="${toString ds.idAttribute}" \
      --setenv ADOPT_SCRIPT="${./scripts/directory-adopt.py}" \
      --working-directory /var/lib/authentik \
      -- ${managePy} shell -c 'exec(open("${./scripts/subject-map.py}").read())' \
      2>&1 | while IFS= read -r line; do
        case "$line" in
          "SUBJECT "*) printf '%s\n' "''${line#SUBJECT }" >> "$tmp" ;;
          *) printf '%s\n' "$line" ;;
        esac
      done
    ${pkgs.coreutils}/bin/sort -o "$tmp" "$tmp"
    if ! ${pkgs.diffutils}/bin/cmp -s "$tmp" "$map"; then
      ${pkgs.coreutils}/bin/chmod 0644 "$tmp"
      ${pkgs.coreutils}/bin/mv "$tmp" "$map"
      echo "subject map updated: $(${pkgs.coreutils}/bin/wc -l < "$map") users"
    fi
  '';

  # Removes Authentik users whose directory account is gone, with the guards
  # in directory-prune.py. Same transient-unit pattern; nothing secret. The
  # output goes through cat so the journal files it under this unit (written
  # straight from the transient unit, it would land under run-u*.service).
  mkDirectoryPrune = ''
    set -o pipefail
    ${config.systemd.package}/bin/systemd-run --wait --pipe --collect \
      ${concatStringsSep " \\\n      " akOptions} \
      --setenv SOURCE_SLUG="${ds.slug}" \
      --setenv MAX_PER_RUN="${toString ds.removeDeletedUsers.maxPerRun}" \
      --setenv KEEP_USER="${optionalString hasDirectory config.services.firn.directory.adminUsername}" \
      --working-directory /var/lib/authentik \
      -- ${managePy} shell -c 'exec(open("${./scripts/directory-prune.py}").read())' \
      2>&1 | ${pkgs.coreutils}/bin/cat
  '';

  resetUser = pkgs.writeShellScriptBin "firn-authentik-reset-user" ''
    set -euo pipefail
    usage() { echo "usage: firn-authentik-reset-user [--yes] <username>" >&2; exit 2; }
    yes=
    if [ "''${1:-}" = --yes ]; then yes=1; shift; fi
    [ $# -eq 1 ] || usage
    name=$1
    [[ $name =~ ^[A-Za-z0-9._@-]{1,150}$ ]] || { echo "not a username: $name" >&2; exit 2; }
    [ "$(${pkgs.coreutils}/bin/id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
    if [ -z "$yes" ]; then
      echo "This deletes $name's Authentik side (MFA devices, sessions, consents, tokens);"
      echo "the directory sync brings them back with the same ID and password."
      read -r -p "Type the username again to go ahead: " again
      [ "$again" = "$name" ] || { echo "not confirmed; nothing changed"; exit 1; }
    fi
    exec ${config.systemd.package}/bin/systemd-run --wait --pipe --collect --quiet \
      ${concatStringsSep " \\\n      " akOptions} \
      --setenv SOURCE_SLUG="${ds.slug}" \
      --setenv RESET_USER="$name" \
      --working-directory /var/lib/authentik \
      -- ${managePy} shell -c 'exec(open("${./scripts/reset-user.py}").read())'
  '';
in
{
  options.services.firn.authentik = {
    directorySource = {
      enable = mkEnableOption ''
        syncing users and groups from an LDAP directory. With
        services.firn.directory on the same host the connection is
        configured for you, including Authentik's own bind account there
      '';
      name = mkOption {
        type = types.str;
        default = "Directory";
        description = "Display name of the LDAP source in Authentik.";
      };
      slug = mkOption {
        type = types.str;
        default = "directory";
        description = "Slug of the LDAP source in Authentik (its stable identifier).";
      };
      url = mkOption {
        type = types.str;
        example = "ldap://127.0.0.1:3890";
        description = ''
          LDAP server URI. Defaults to the local services.firn.directory
          listener when that module is enabled on this host.
        '';
      };
      baseDn = mkOption {
        type = types.str;
        example = "dc=example,dc=com";
        description = ''
          Base DN of the directory. Defaults to services.firn.directory.baseDn
          when that module is enabled on this host.
        '';
      };
      bindUser = mkOption {
        type = types.str;
        default = "authentik";
        description = ''
          Directory account Authentik binds as (uid under ou=people). With
          services.firn.directory on this host the account is declared there
          automatically, in lldap_password_manager when passwordWriteback is
          on (lldap_strict_readonly otherwise).
        '';
      };
      bindPasswordFile = mkOption {
        type = secretPath;
        description = ''
          Runtime path to a file holding the bind account's password,
          readable by root. It reaches only the unit that stores it in
          Authentik, as a systemd credential; with services.firn.directory on
          this host it is also the account's managed password there.
        '';
      };
      passwordWriteback = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Write password changes made in Authentik back to the directory, so
          the directory stays the source of truth for passwords too.
        '';
      };
      idAttribute = mkOption {
        type = types.nullOr types.str;
        default = "entryUUID";
        description = ''
          Directory attribute holding each account's permanent ID (lldap and
          OpenLDAP: entryUUID). The sync stores it on the Authentik user, and
          OIDC clients from services.firn.authentik.oidcClients send it to
          apps as the user's ID (sub). It belongs to the directory account,
          so it survives the Authentik user being deleted and re-created,
          and a new account that reuses a username gets a new one. Users
          without it (local Authentik users) keep Authentik's own hashed ID.
          Apps that already know users by the hashed ID learn the new one
          from subjectMap. null = apps get Authentik's hashed ID for
          everyone.
        '';
      };
      subjectMap = mkOption {
        type = types.str;
        default = "/run/firn-authentik/subject-map";
        readOnly = true;
        description = ''
          File listing, one user per line, "<old ID> <new ID>": the hashed ID
          an app may know a directory user by, and the directory ID OIDC
          clients send instead. Written by authentik-subject-map.service from
          the directory itself, so it is complete before the sync switches a
          user over; refreshed every 10 minutes, and only rewritten when it
          changes. App-side modules watch it and link each
          account to its new ID. Mode 0644; it holds no secrets or usernames.
        '';
      };
      removeDeletedUsers = {
        enable = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Remove an Authentik user once their directory account is gone, so
            the directory decides who exists: removing someone there removes
            them here too (sessions, MFA devices, consents). Checked every
            interval by authentik-directory-prune.service. Only users that came
            from this source are considered, and superusers are never removed.
            To lock someone out but keep their account, deactivate them in
            Authentik instead; deleting a user only in Authentik doesn't
            remove them, the next sync brings them back.
          '';
        };
        maxPerRun = mkOption {
          type = types.ints.positive;
          default = 5;
          description = ''
            Most users one run may remove. A run that would remove more removes
            none and fails the unit instead: a directory answering with far
            fewer users than before is more likely misconfigured or damaged
            than emptied on purpose. The search failing, or finding no users
            at all, is refused the same way.
          '';
        };
        interval = mkOption {
          type = types.str;
          default = "10min";
          description = "How often to check, as a systemd time span.";
        };
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    (mkIf ds.enable {
      services.firn.authentik.generatedBlueprints."firn-directory-source.yaml" = directorySourceBlueprint;
      environment.systemPackages = [ resetUser ];
    })

    # ── Directory source: bind password + first sync ────────────────────────
    (mkIf ds.enable {
      systemd.services.authentik-directory-source-setup = {
        description = "Store the directory LDAP source's bind password and queue a sync";
        after = [
          "authentik-migrate.service"
          "authentik-worker.service"
          "firn-directory-provision.service"
        ];
        wantedBy = [ "multi-user.target" ];
        # Re-run (and so re-sync) whenever provisioning re-runs: a group
        # declared or a membership added reaches Authentik at once, not at
        # the next scheduled sync. That matters for the enrollment gate.
        partOf = optional hasDirectory "firn-directory-provision.service";
        restartTriggers = [ directorySourceBlueprint ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = 300;
        };
        script = mkDirectorySourceSetup;
      };
    })

    # ── Directory source: subject map for apps ──────────────────────────────
    # Runs before the setup unit queues its sync, so on a boot that switches
    # users to their directory ID the map is already there; the timer picks
    # up users linked later.
    (mkIf (ds.enable && ds.idAttribute != null) {
      systemd.tmpfiles.rules = [ "d ${dirOf ds.subjectMap} 0755 root root -" ];
      systemd.services.authentik-subject-map = {
        description = "Publish the directory IDs apps know users by";
        after = [ "authentik-migrate.service" ] ++ optional hasDirectory "firn-directory-provision.service";
        before = [ "authentik-directory-source-setup.service" ];
        wantedBy = [ "authentik-directory-source-setup.service" ];
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = 300;
        };
        script = mkSubjectMap;
      };
      systemd.timers.authentik-subject-map = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "10min";
          OnUnitInactiveSec = "10min";
        };
      };
    })

    # ── Directory source: remove users whose directory account is gone ──────
    (mkIf (ds.enable && ds.removeDeletedUsers.enable) {
      systemd.services.authentik-directory-prune = {
        description = "Remove Authentik users whose directory account is gone";
        after = [ "authentik-directory-source-setup.service" ];
        requires = [ "authentik.service" ];
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = 300;
        };
        script = mkDirectoryPrune;
      };
      systemd.timers.authentik-directory-prune = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "15min";
          OnUnitInactiveSec = ds.removeDeletedUsers.interval;
        };
      };
    })

    # ── Directory source: wire up firn directory on the same host ──────────
    # Connection defaults, and Authentik's bind account declared in the
    # directory with a config-owned password.
    (optionalAttrs directoryDeclared (mkIf (ds.enable && hasDirectory) {
      services.firn.authentik.directorySource = {
        url = mkDefault "ldap://127.0.0.1:${toString config.services.firn.directory.ldap.port}";
        baseDn = mkDefault config.services.firn.directory.baseDn;
      };
      services.firn.directory.users.${ds.bindUser} = {
        email = mkDefault "${ds.bindUser}@firn.invalid";
        displayName = mkDefault "Authentik";
        groups = [ (if ds.passwordWriteback then "lldap_password_manager" else "lldap_strict_readonly") ];
        passwordFile = ds.bindPasswordFile;
      };
    }))
  ]);
}
