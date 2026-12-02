# directory: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.directory`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [directory](../directory.md).

| File | Options | Units and commands |
|---|---|---|
| [modules/directory](#modulesdirectory) | 0 | 9 |
| [options](#options) | 26 | 0 |

## modules/directory

[`modules/directory/default.nix`](../../modules/directory/default.nix)

Makes `firn-directory-enroll.socket`, `firn-directory-enroll@.service`, `firn-directory-groups.service`, `firn-directory-groups.timer`, `firn-directory-guard.service`, `firn-directory-guard.timer`, `firn-directory-provision.service`, `firn-directory-repair.service`, `lldap-state-dir.service`.

## options

[`modules/directory/options.nix`](../../modules/directory/options.nix)

### `adminPasswordFile`

Runtime path to a file holding the lldap admin password, readable by
root. It reaches lldap and the provisioning unit as a systemd
credential, so neither the lldap user nor any other service can read
the source file. Config is authoritative for the admin password: it
is reset to this value on every start.

- Type: absolute path to a runtime secret file (a string, outside the Nix store)

### `adminUsername`

Username of lldap's built-in admin account.

- Type: string
- Default: `"admin"`

### `baseDn`

LDAP base DN. Users live under ou=people and groups under ou=groups
of it. Changing it later means re-binding every LDAP client.

- Type: string
- Example: `"dc=example,dc=com"`

### `dashboard.domain`

server_name for lldap's admin web UI vhost on firn web. null =
"ldap.<internalDomain>" when firn dns is on this host, otherwise no
vhost.

- Type: null or string
- Default: `null`

### `dashboard.tls`

Serve the admin UI vhost over TLS with an ACME certificate
(services.firn.web.vhosts.<domain>.tls). Recommended: the admin
password is entered there.

- Type: boolean
- Default: `false`

### `enable`

Whether to enable the user directory (lldap): users and groups as the source of truth for the other services.

- Type: boolean
- Default: `false`
- Example: `true`

### `enrollment.clientGroup`

Unix group allowed to connect to the socket (mode 0660). Add the
front end's unit to it with SupplementaryGroups.

- Type: string
- Default: `"firn-directory-enroll-clients"`

### `enrollment.enable`

Whether to enable the enrollment endpoint: a local socket through which a sign-up front
end (services.firn.authentik.enrollment) creates directory accounts.
One instance per connection; it holds the lldap admin password as a
systemd credential, and only members of clientGroup can connect
.

- Type: boolean
- Default: `false`
- Example: `true`

### `enrollment.grantableGroups`

Groups an enrollment may put the new account in; a request asking
for any other group is refused. Each must be declared in
services.firn.directory.groups, and lldap's built-in groups
(lldap_admin, …) can never be granted.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "members"
    "git-users"
  ]
  ```

### `enrollment.heldNamesDir`

Directory where apps list the usernames they still have accounts
under, one file per app, one name per line (files starting with
a dot are skipped as writes in progress). Enrollment refuses those
names as taken: a name is free only once every app has let go of
it, so a newcomer can't inherit someone's old account. Freeing a
name is an admin step: delete the old account in the app.

- Type: string
- Read-only
- Default: `"/run/firn-directory/held-names"`

### `enrollment.minPasswordLength`

Shortest password a new account may have.

- Type: integer between 8 and 128 (both inclusive)
- Default: `12`

### `enrollment.socket`

Path of the enrollment socket.

- Type: string
- Read-only
- Default: `"/run/firn-directory-enroll.sock"`

### `groupMembers`

Directory with one file per declared group, one member per line:
"<directory ID> <username>", the directory ID being the account's
uuid (LDAP entryUUID, what Authentik sends apps as the user's ID).
Written by firn-directory-groups.service after provisioning and
every 10 minutes, each file replaced only when it changed. For
app-side modules that act on membership, e.g. blocking sign-in for
people who left a group. Mode 0644; usernames and IDs only.

- Type: string
- Read-only
- Default: `"/run/firn-directory/groups"`

### `groups`

Groups to create, keyed by name. lldap's built-in groups
(lldap_admin, lldap_password_manager, lldap_strict_readonly) exist
already and need no entry.

- Type: attribute set of (submodule)
- Default: `{ }`
- Example: `{ family = { }; git-admins = { }; }`

### `http.address`

Address lldap's web UI and API bind to.

- Type: string
- Default: `"127.0.0.1"`

### `http.port`

Port of lldap's web UI and API.

- Type: 16 bit unsigned integer; between 0 and 65535 (both inclusive)
- Default: `17170`

### `jwtSecretFile`

Runtime path to a file holding lldap's JWT signing secret, readable
by root. null = lldap generates one on first start and keeps it in
its own state directory (readable only by the lldap user).

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `ldap.address`

Address the LDAP listener binds to. Use 0.0.0.0 to serve LDAP clients on the LAN.

- Type: string
- Default: `"127.0.0.1"`

### `ldap.port`

LDAP listener port.

- Type: 16 bit unsigned integer; between 0 and 65535 (both inclusive)
- Default: `3890`

### `stateDir`

Where lldap's database lives: the directory itself, every user's ID
included. Losing it means new IDs for everyone, and apps that know
people by ID see strangers. Anything but /var/lib/lldap is
bind-mounted there, with a static lldap user instead of nixpkgs'
DynamicUser; data already in /var/lib/private/lldap (or
/var/lib/lldap) is copied over once, the original left in place.
The parent must be mounted by the host.

- Type: string
- Default: `"${services.firn.stateDir}/lldap", or "/var/lib/lldap" when that is null`

### `users`

Users to create in the directory, keyed by username. Other modules
can add entries; attrsOf merges them. Users created by hand are left
alone, and a user removed here is not deleted from the directory.

- Type: attribute set of (submodule)
- Default: `{ }`

### `users.<name>.displayName`

Display name. null = leave whatever the directory has.

- Type: null or string
- Default: `null`

### `users.<name>.email`

Account email. It is unique in lldap, and OIDC apps match
users by it. Config is authoritative: provisioning resets it
when it differs.

- Type: string

### `users.<name>.groups`

Groups the user is added to: names from
services.firn.directory.groups or lldap's built-ins.
Additive: memberships added by hand are left alone.

- Type: list of string
- Default: `[ ]`

### `users.<name>.initialPasswordFile`

Runtime path to a file holding the user's first password,
readable by root. It is set only when provisioning creates
the user; afterwards the user owns their password and config
never touches it. The file reaches the provisioning unit as a
systemd credential, so only that unit can read it.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `users.<name>.passwordFile`

Runtime path to a file holding a password that config owns,
readable by root: provisioning sets it whenever the account
can't bind with it. Meant for service accounts other modules
bind as (e.g. Authentik's). Mutually exclusive with
initialPasswordFile; same credential handling.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`
