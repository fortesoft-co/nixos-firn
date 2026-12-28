# authentik: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.authentik`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [authentik](../authentik.md).

| File | Options | Units and commands |
|---|---|---|
| [blueprints](#blueprints) | 1 | 0 |
| [dashboard](#dashboard) | 5 | 0 |
| [delete-guard](#delete-guard) | 0 | 2 |
| [forward-auth](#forward-auth) | 6 | 0 |
| [gate-groups](#gate-groups) | 0 | 1 |
| [joining](#joining) | 8 | 3 |
| [ldap](#ldap) | 6 | 3 |
| [member-lists](#member-lists) | 3 | 2 |
| [mfa](#mfa) | 3 | 0 |
| [oidc](#oidc) | 8 | 1 |
| [outposts](#outposts) | 4 | 1 |
| [secrets](#secrets) | 7 | 1 |
| [server](#server) | 13 | 1 |
| [users](#users) | 20 | 4 |

## blueprints

[`modules/authentik/blueprints.nix`](../../modules/authentik/blueprints.nix)

### `blueprints`

Your own Authentik blueprints, keyed by file name (without `.yaml`). Each
is a Nix attribute set, written out as YAML, or a path to a YAML file.
Authentik applies them at start and again from time to time, alongside its
own. A blueprint applies itself only when its `metadata.labels` include
`blueprints.goauthentik.io/instantiate: "true"`. See Authentik's
[blueprint reference](https://docs.goauthentik.io/customize/blueprints/).

- Type: attribute set of (absolute path or (attribute set))
- Default: `{ }`
- Example:

  ```nix
  {
    hermes-forward-auth = {
      version = 1;
      metadata.name = "hermes-forward-auth";
      metadata.labels."blueprints.goauthentik.io/instantiate" = "true";
      entries = [ { ... } ];
    };
  }
  ```

## dashboard

[`modules/authentik/dashboard.nix`](../../modules/authentik/dashboard.nix)

### `dashboard`

Where Authentik is reached: the login, people's own settings and the admin
interface, all on one name, served by firn web.

- Type: submodule
- Default: `{ }`

### `dashboard.domain`

Local name for Authentik. `null` = `auth.<internalDomain>` when firn dns
runs on this host; otherwise there's no local name. With `publicDomain`
set to a different name, this one redirects there.

- Type: null or string
- Default: `null`

### `dashboard.publicDomain`

Public name for Authentik, for example `auth.example.com`: reachable from
the internet through the tunnel, and directly from the LAN. Setting it:

- serves it with a certificate, and answers it locally when firn dns runs
  on this host;
- adds the tunnel's route and its public DNS record;
- redirects `domain` to it, because passkeys only work on the name they
  were made on;
- makes it the default `url`.

The admin interface is refused to anyone coming through the tunnel. Signing
in, people's own settings and signing in to apps work from anywhere. Pair it
with `mfa.enforce`.

- Type: null or string
- Default: `null`
- Example: `"auth.example.com"`

### `dashboard.tls`

Serve the local name (`domain`) over HTTPS, with a certificate from ACME.
Recommended: passwords and sign-ins to apps pass through it. `url` follows.

- Type: boolean
- Default: `false`

### `url`

The address browsers and apps reach Authentik at, without a trailing
slash. Apps' OIDC addresses are built from it:
`<url>/application/o/<slug>/`. Defaults to `https://<publicDomain>` when
that's set, otherwise to the local `domain` (`https` with `tls`). Needed
for `oidcClients` when neither is set.

- Type: null or string
- Default: `null`
- Example: `"https://auth.lan.example.com"`

## delete-guard

[`modules/authentik/delete-guard/default.nix`](../../modules/authentik/delete-guard/default.nix)

Makes `firn-authentik-delete-check.socket`, `firn-authentik-delete-check@.service`.

## forward-auth

[`modules/authentik/forward-auth.nix`](../../modules/authentik/forward-auth.nix)

### `apps`

Apps without a login of their own, keyed by name: Authentik signs people in
before nginx lets them through. Each gets a proxy provider and an
application in Authentik, kept as declared here. Needs `outposts.proxy`.

- Type: attribute set of (submodule)
- Default: `{ }`

### `apps.<name>.groups`

Groups allowed in: a member of any of them passes, anyone else gets
Authentik's access-denied page. Empty = everyone who can sign in. Groups
firn declares are waited for until they exist; any other must already
exist in Authentik.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "admins"
  ]
  ```

### `apps.<name>.host`

The address people open, for example `https://dashboard.lan.example.com`.
The firn web vhost with that name gets the sign-in check.

- Type: string

### `apps.<name>.internalHost`

Where the app listens, for `mode = "proxy"` only: for example
`http://127.0.0.1:8080`.

- Type: null or string
- Default: `null`

### `apps.<name>.metaLaunchUrl`

What the app launcher opens. `null` = `host`.

- Type: null or string
- Default: `null`

### `apps.<name>.mode`

`forward_single`: nginx serves the app and asks the outpost about each
request, one name per app. `forward_domain`: the same, for every name
under a domain. `proxy`: the outpost serves the app itself, from
`internalHost`.

- Type: one of "forward_single", "forward_domain", "proxy"
- Default: `"forward_single"`

## gate-groups

[`modules/authentik/gate-groups/default.nix`](../../modules/authentik/gate-groups/default.nix)

Makes `firn-authentik-gate-groups.service`.

## joining

[`modules/authentik/joining/default.nix`](../../modules/authentik/joining/default.nix)

Makes `firn-joining-recheck.service`, `firn-joining-recheck.timer`, `firn-joining.service`.

### `joining.heldNamesDir`

Directory where apps list the usernames they still have accounts
under, one file per app, one name per line (services.firn.appAccess
writes them; files starting with a dot are skipped). Someone joining
can't take those names, so a newcomer can't inherit someone's old
account in an app. A name is free once every app has let go of it:
delete the old account in the app.

- Type: string
- Read-only
- Default: `"/run/firn-held-names"`

### `joining.inviteDays`

Longest an invitation stays valid. One made longer, or not single
use, is changed to this within minutes, and refused if it's used
before then.

- Type: positive integer, meaning >0
- Default: `14`

### `joining.minPasswordLength`

Shortest password someone joining may choose.

- Type: positive integer, meaning >0
- Default: `12`

### `joining.mode`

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

- Type: one of "closed", "invite"
- Default: `"invite"`

### `joining.notMemberMessage`

Shown to someone outside `firn_members` who signs in with the right password.

- Type: string
- Default: `"This account can't sign in yet. Ask an admin to let you in."`

### `joining.offeredGroups`

Groups an invitation may give, besides `firn_members`: its fixed data
`{"groups": ["git-users"]}`. Each must be declared in `groups`, and
none may be an admin group. An invitation giving any other group, or
setting anything but `username`, `name`, `email` and `groups`, is
refused when it's used.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "git-users"
  ]
  ```

### `joining.slug`

Slug of the join flow: invitation links go to `/if/flow/<slug>/`.

- Type: string
- Default: `"join"`

### `joining.title`

Heading of the join flow.

- Type: string
- Default: `"Create your account"`

## ldap

[`modules/authentik/ldap/default.nix`](../../modules/authentik/ldap/default.nix)

Makes `firn-ldap-recheck.service`, `firn-ldap-recheck.timer`, `firn-ldap.service`.

### `ldap.baseDn`

Where people and groups are found: `ou=users,<baseDn>` and
`ou=groups,<baseDn>`. Required.

- Type: null or string
- Default: `null`
- Example: `"dc=example,dc=com"`

### `ldap.enable`

Whether to enable people and groups over LDAP, through Authentik's LDAP outpost, for apps
and hosts that only speak LDAP. Everyone appears with their uid number
(see `users.<name>.uidNumber`).

- Type: boolean
- Default: `false`
- Example: `true`

### `ldap.groups`

Declared groups whose members may bind as themselves, with their own
password (and, with `mfa.enforce`, their authenticator code after a
`;`: `password;123456`). Only `firn_members` and admins get through,
and someone with only a passkey can't. Empty: nobody binds as
themselves, which is all an app that only looks people up needs.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "files"
  ]
  ```

### `ldap.listen`

Address and port the LDAP outpost listens on. Only this host: a
bind sends the password unencrypted.

- Type: string
- Default: `"127.0.0.1:3389"`

### `ldap.searchAccounts`

Built-in accounts (`users.<name>.builtIn`) that bind to look up
everyone: apps and hosts reading people and groups. They see every
person and group, need no `firn_members` and no second factor, and are
the only accounts with that right (the role `firn-ldap-search`,
set back if changed in Authentik). With `mfa.enforce`, their
password must not contain `;`.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "ldap-search"
  ]
  ```

### `ldap.tokenKeyFile`

File with the LDAP outpost's token, read at runtime (`openssl rand
-hex 32` makes one). Required. It's set as the outpost's token in
Authentik on every start, so it survives a rebuilt database.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

## member-lists

[`modules/authentik/member-lists/default.nix`](../../modules/authentik/member-lists/default.nix)

Makes `firn-member-lists.service`, `firn-member-lists.timer`.

### `memberLists.adminsFile`

The Authentik admins who are enabled, in the same form as the group files.

- Type: string
- Read-only
- Default: `"/run/firn-authentik/admins"`

### `memberLists.dir`

Directory with a file per group in `groups`, one person per line:
"<ID> <username>", the ID being the one apps get. Disabled people
are left out; someone in a group inside another counts as in both.
Updated every minute, each file replaced only when it changed. A
group Authentik doesn't have gets no file. Mode 0644: IDs and
usernames only.

- Type: string
- Read-only
- Default: `"/run/firn-authentik/members"`

### `memberLists.groups`

Groups to list in `dir`. services.firn.appAccess adds the groups its
apps use; add others for scripts of your own. Empty: no lists, and
no unit.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "git-users"
  ]
  ```

## mfa

[`modules/authentik/mfa.nix`](../../modules/authentik/mfa.nix)

### `mfa.enforce`

Whether to enable requiring a second factor at every sign-in. People without one set one up
at their next sign-in. API tokens aren't affected.

- Type: boolean
- Default: `false`
- Example: `true`

### `mfa.methods`

Second factors people can set up and use: `webauthn` (passkeys and
security keys) and `totp` (authenticator apps).

- Type: non-empty (list of (one of "webauthn", "totp"))
- Default:

  ```nix
  [
    "webauthn"
    "totp"
  ]
  ```

### `mfa.recoveryCodes`

Also accept recovery codes. People create them in their settings once
they have another factor; they can't be the only one.

- Type: boolean
- Default: `true`

## oidc

[`modules/authentik/oidc/default.nix`](../../modules/authentik/oidc/default.nix)

Makes `firn-authentik-provider-secret-setup.service`.

### `oidcClients`

Apps that sign people in with OIDC, keyed by slug. Each gets a provider
and an application in Authentik, kept as declared here. The app's issuer is
`<url>/application/o/<slug>/`. Its client secret is the one in
`clientSecretFile`, which the app reads too; for an app on another host,
give it the same secret there.

- Type: attribute set of (submodule)
- Default: `{ }`

### `oidcClients.<name>.clientId`

Client ID the app sends.

- Type: string
- Default: `"‹name›"`

### `oidcClients.<name>.clientSecretFile`

File with the client secret, read at runtime. It's set on the provider in
Authentik on every start; the app reads the same file.

- Type: absolute path to a runtime secret file (a string, outside the Nix store)

### `oidcClients.<name>.groups`

Groups allowed to use the app: a member of any of them passes. Empty =
everyone who can sign in. Groups firn declares are waited for until they
exist; any other must already exist in Authentik.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "git-users"
  ]
  ```

### `oidcClients.<name>.launchUrl`

What the app launcher opens.

- Type: null or string
- Default: `null`

### `oidcClients.<name>.name`

Name shown in the app launcher.

- Type: string
- Default: `"‹name›"`

### `oidcClients.<name>.redirectUris`

Addresses Authentik may send people back to after signing in, matched
exactly.

- Type: non-empty (list of string)

### `providerSecrets`

Client secrets for OAuth2 providers made another way (your own
`blueprints`, or the admin interface), keyed by provider name: a file each,
read at runtime. On every start, firn waits for the provider and sets its
secret to the file's, so the app and Authentik read the same file. Start
the app after `firn-authentik-provider-secret-setup.service`.

- Type: attribute set of absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `{ }`

## outposts

[`modules/authentik/outposts/default.nix`](../../modules/authentik/outposts/default.nix)

Makes `firn-authentik-outpost-setup.service`.

### `outposts`

Authentik's proxy outpost, which checks sign-ins for `apps`. It's
registered in Authentik with its token on every start, so nothing
needs setting up in the admin interface. The LDAP outpost is
`ldap`'s.

- Type: submodule
- Default: `{ }`

### `outposts.proxy.enable`

Whether to enable the proxy outpost, which checks sign-ins for `apps`.

- Type: boolean
- Default: `false`
- Example: `true`

### `outposts.proxy.listenHTTP`

Address and port the proxy outpost listens on, for nginx on this host.
Browsers reach it through each app's own name.

- Type: string
- Default: `"127.0.0.1:9005"`

### `outposts.proxy.tokenKeyFile`

File with the proxy outpost's token, read at runtime (`openssl rand -hex
32` makes one). Required when the outpost is on. It's set as the outpost's
token in Authentik on every start, so it survives a rebuilt database.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

## secrets

[`modules/authentik/secrets.nix`](../../modules/authentik/secrets.nix)

Makes `firn-authentik-secrets.service`.

### `bootstrap`

The first admin, `akadmin`, created at the first start while there's no
admin. Ignored after that: change the admin in Authentik.

- Type: submodule
- Default: `{ }`

### `bootstrap.email`

akadmin's email address. Not secret: it's in the Nix store.

- Type: null or string
- Default: `null`

### `bootstrap.passwordFile`

File with akadmin's password, read at the first start. Not together with
`passwordHashFile`.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `bootstrap.passwordHashFile`

File with a hash of akadmin's password, instead of the password
(`ak hash_password` makes one). Not together with `passwordFile`.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `bootstrap.tokenFile`

File with an API token for akadmin, created at the first start, so
scripts can use the API without signing in first.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `environmentFile`

Your own environment file instead, for example from another secrets
tool. Used only when `secrets` is empty; it needs `AUTHENTIK_SECRET_KEY`.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `secrets`

Secret environment variables for Authentik, keyed by variable name: a file
each, holding the bare value, read at runtime. They're put together in a
file only root can read, never in the Nix store. `AUTHENTIK_SECRET_KEY` is
required (`openssl rand -base64 60` makes one).

- Type: attribute set of absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `{ }`
- Example:

  ```nix
  {
    AUTHENTIK_SECRET_KEY = config.age.secrets.authentik-secret-key.path;
    AUTHENTIK_EMAIL__PASSWORD = "/run/secrets/authentik-email";
  }
  ```

## server

[`modules/authentik/server.nix`](../../modules/authentik/server.nix)

Makes `firn-state-authentik.service`.

### `database`

Authentik's database.

- Type: submodule
- Default: `{ }`

### `database.create`

Create a local PostgreSQL database and user. `false` = use your own, set
in `settings.postgresql`. The local database lives in PostgreSQL's own data
directory, not in `stateDir`.

- Type: boolean
- Default: `true`

### `email`

Sending email, as in Authentik's `email` settings; other keys are passed on
as they are. The password goes in `secrets.AUTHENTIK_EMAIL__PASSWORD`.

- Type: open submodule of (attribute set)
- Default: `{ }`

### `email.from`

Sender address.

- Type: string
- Default: `"authentik@localhost"`

### `email.host`

SMTP server.

- Type: string
- Default: `"localhost"`

### `email.port`

SMTP port.

- Type: 16 bit unsigned integer; between 0 and 65535 (both inclusive)
- Default: `25`

### `email.use_ssl`

Connect with TLS from the start (usually port 465).

- Type: boolean
- Default: `false`

### `email.use_tls`

Switch to TLS after connecting (STARTTLS, usually port 587).

- Type: boolean
- Default: `false`

### `email.username`

SMTP user name. The password goes in
`secrets.AUTHENTIK_EMAIL__PASSWORD`.

- Type: null or string
- Default: `null`

### `enable`

Whether to enable Authentik: its server, worker and database.

- Type: boolean
- Default: `false`
- Example: `true`

### `environment`

Environment variables for Authentik that aren't secret: they're in the
Nix store. Secrets go in `secrets`.

- Type: attribute set of string
- Default: `{ }`

### `settings`

Authentik's settings, written to its `config.yml`, for anything the other
options don't cover: see Authentik's
[configuration reference](https://docs.goauthentik.io/install-config/configuration/).
Wins over `email` and `database` where both set a value. In the Nix store,
so no secrets: those go in `secrets`.

- Type: attribute set
- Default: `{ }`

### `stateDir`

Where Authentik keeps its files: uploaded media and certificates. Its
database is separate (see `database`). Anything other than
`/var/lib/authentik` is mounted there, and files already in the old place
are copied over once. The parent directory must be mounted by the host.

- Type: string
- Default: `"${services.firn.stateDir}/authentik", or "/var/lib/authentik" when that is null`

## users

[`modules/authentik/users/default.nix`](../../modules/authentik/users/default.nix)

Makes `firn-users-recheck.service`, `firn-users-recheck.timer`, `firn-users.service`, `firn-users` (command).

### `groups`

Groups to create, keyed by name. Members who aren't declared people
are managed in Authentik. A group removed from here is left as it
is.

- Type: attribute set of (submodule)
- Default: `{ }`
- Example: `{ family = { }; operators.admin = true; }`

### `groups.<name>.admin`

Whether members are Authentik admins.

- Type: boolean
- Default: `false`

### `groups.<name>.gidNumber`

The group's gid number: which group owns files. Required,
unique among people and groups, from 20000-28999 (the build
error names the next free one); a group taken over keeps the
one it was given, as `firn-users show-group` prints it.

- Type: null or integer between 20000 and 59999 (both inclusive)
- Default: `null`
- Example: `20100`

### `maxUserRemovals`

Most people that removing them from users may disable at once. When
more are gone none is disabled and firn-users.service fails, so a
broken config can't lock everybody out.

- Type: unsigned integer, meaning >=0
- Default: `5`

### `reservedUsernames`

Usernames held for accounts that don't exist in Authentik yet. Firn
reports any account outside config that has one, and they can't be
declared in `users`.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "alerts"
  ]
  ```

### `shipped.groups.<name>.admin`

- Type: boolean
- Default: `false`

### `shipped.groups.<name>.gidNumber`

- Type: signed integer

### `shipped.users.<name>.groups`

- Type: list of string
- Default: `[ ]`

### `shipped.users.<name>.id`

- Type: string

### `shipped.users.<name>.uidNumber`

- Type: signed integer

### `users`

People config owns, keyed by username. Everyone else is managed in
Authentik and left alone. Someone removed from here is disabled, not
deleted.

- Type: attribute set of (submodule)
- Default: `{ }`

### `users.<name>.builtIn`

An account the system itself relies on, such as an admin
account or one a service signs in with, rather than a person.
It's made on the first deploy even with no password, so its
name and ID can't be taken first, and an existing account is
never taken over in its place: the deploy fails instead. Its
password is always `passwordFile`'s.

- Type: boolean
- Default: `false`

### `users.<name>.displayName`

Display name. null = not owned by config (the username at first).

- Type: null or string
- Default: `null`

### `users.<name>.email`

Email address. null = not owned by config.

- Type: null or string
- Default: `null`

### `users.<name>.groups`

Every group the person is in: names from
services.firn.authentik.groups, or "authentik Admins".
Memberships added elsewhere are removed.

- Type: list of string
- Default: `[ ]`

### `users.<name>.id`

Permanent ID, a lowercase UUID; required (`uuidgen` makes
one). Apps know the person by it, so it survives renames and
a rebuilt database. Never change it: that would be a
different person, and applying it fails.

- Type: null or string matching the pattern [0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}
- Default: `null`
- Example: `"6f1c2b0a-4d1e-4c55-9a53-0b7c1f3f2d11"`

### `users.<name>.initialPasswordFile`

File with the person's first password, read at runtime. Used
only when they're first created; after that the password is
theirs. `null` = no password: an admin sends them a reset
link. Not for built-in accounts: they have `passwordFile`.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `users.<name>.passwordFile`

Built-in accounts only: file with the password, read at
runtime. A password changed in Authentik is set back to it
within minutes. `null` = no password works, so nobody can sign
in as it.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `users.<name>.uidNumber`

The person's uid number, also their own group's gid: who owns
their files, on shares and wherever Authentik's LDAP is read.
Required, unique among people and groups, from 20000-28999
(the build error names the next free one). Someone taken over
keeps the number they were given (30000 and up), as
`firn-users show` prints it. Never change it once files carry
it, and never reuse one: firn refuses a number it gave
before.

- Type: null or integer between 20000 and 59999 (both inclusive)
- Default: `null`
- Example: `20001`

### `users.<name>.usedBy`

Built-in accounts only: what signs in as it. While this isn't
empty, the build fails until `passwordFile` is set.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "netdata"
  ]
  ```
