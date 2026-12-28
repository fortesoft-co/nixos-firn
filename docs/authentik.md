# authentik

`nixosModules.authentik` · options under `services.firn.authentik`

Single sign-on with [Authentik](https://goauthentik.io), configured from
Nix: OIDC clients, forward auth for apps without a login, people and groups
declared here, invitations, enforced MFA and a public login. Nothing needs the admin UI. It builds on
[authentik-nix](https://github.com/nix-community/authentik-nix), which the
flake brings in.

```nix
services.firn.authentik = {
  enable = true;
  secrets.AUTHENTIK_SECRET_KEY = "/run/secrets/authentik-secret-key";
  bootstrap = {
    email = "admin@example.com";
    passwordFile = "/run/secrets/authentik-admin";
    tokenFile = "/run/secrets/authentik-api-token";
  };
  dashboard.tls = true;                 # https://auth.lan.example.com
  mfa.enforce = true;
  users.firn_admin.passwordFile = "/run/secrets/firn-admin";
};
```

- [Setup and secrets](#setup-and-secrets)
- [Apps with OIDC](#apps-with-oidc)
- [Apps without a login](#apps-without-a-login)
- [Declared people](#declared-people)
- [Joining and signing in](#joining-and-signing-in)
- [User IDs apps see](#user-ids-apps-see)
- [LDAP](#ldap)
- [MFA](#mfa)
- [Going public](#going-public)
- [Anything else](#anything-else)
- [All options](reference/authentik.md), by file, with the units each makes

## Setup and secrets

Every secret is a runtime file. `secrets` maps the environment variables
Authentik reads to files; the module assembles them into a root-only
environment file at boot. `AUTHENTIK_SECRET_KEY` is required:

```sh
openssl rand -base64 60 > authentik-secret-key
```

The admin you sign in as is `firn_admin`, which firn ships (see
[What firn ships](#what-firn-ships)). It can sign in once
`users.firn_admin.passwordFile` is set.

`bootstrap` seeds Authentik's own `akadmin` on the first start, so there is
no `/setup` page to race. It is read only while no admin exists. Without
`passwordFile`, akadmin can't sign in; with it, akadmin is a spare
superuser. `passwordHashFile` takes a hash (`ak hash_password`) instead of
the password. `tokenFile` gives akadmin an API token for scripts.

Locked out of `firn_admin`? Root on the server can always get back in:
`firn-users unlock firn_admin` lifts a lock, and
`ak create_recovery_key 1 firn_admin` prints a link that signs in once, to
set a new password (and with MFA, a new second factor).

The database is a local Postgres created for you (`database.create`). Its
data is in `services.postgresql.dataDir`, which this module doesn't move:
back it up or relocate it on its own. Authentik's files (media,
certificates) are in `stateDir`, which follows
[`services.firn.stateDir`](state.md).

The admin UI is on `auth.<internalDomain>` when [dns](dns.md) and
[web](web.md) are on the host. It carries logins, so turn on
`dashboard.tls`. `url`, the base URL apps are given, follows it.

## Apps with OIDC

```nix
services.firn.authentik.oidcClients.wiki = {
  name = "Wiki";
  clientSecretFile = "/run/secrets/wiki-oidc";   # the app reads the same file
  redirectUris = [ "https://wiki.lan.example.com/oauth/callback" ];
  launchUrl = "https://wiki.lan.example.com/";
  groups = [ "family" ];
};
```

The client gets a confidential OAuth2 provider (authorization code and
refresh token grants; `openid`, `email` and `profile` scopes) and an
application in the launcher, through a generated blueprint. Only members of
`groups` pass (empty = everyone). `firn-authentik-provider-secret-setup` keeps
the provider's secret equal to the file, so the app and Authentik never
disagree. Point the app at:

```
${config.services.firn.authentik.url}/application/o/wiki/.well-known/openid-configuration
```

For an app on another host, give it the same secret there. Writing the
client into an app's own config is app glue: it belongs in a small module
next to the app.

`providerSecrets` does the same secret-pinning for a provider you made
yourself (in a blueprint or the UI), keyed by its name.

## Apps without a login

Put them behind forward auth. The app's vhost gets an nginx `auth_request`
gate, so nothing reaches the app before the person signs in:

```nix
services.firn.web.vhosts."dashboard.lan.example.com" = { port = 3000; tls = true; };

services.firn.authentik = {
  outposts.proxy = {
    enable = true;
    tokenKeyFile = "/run/secrets/authentik-proxy-token";   # openssl rand -hex 32
  };
  apps.dashboard.host = "https://dashboard.lan.example.com";
};
```

Each app gets a proxy provider and an application, assigned to the proxy
outpost. `groups` limits who gets through, as with OIDC clients:
`apps.dashboard.groups = [ "admins" ];` lets only that group in, and
everyone else who signs in sees Authentik's "access denied" page. `firn-authentik-outpost-setup` creates the outpost and sets its token
from the file on every boot, so a rebuilt database needs nothing by hand.
`mode = "proxy"` makes the outpost itself the proxy (to `internalHost`)
instead of nginx.

Apps that only speak LDAP read Authentik over [LDAP](#ldap).

## Declared people

```nix
services.firn.authentik = {
  groups = {
    family.gidNumber = 20100;
    operators = {
      admin = true;                     # members are Authentik admins
      gidNumber = 20101;
    };
  };
  users.alice = {
    id = "6f1c2b0a-4d1e-4c55-9a53-0b7c1f3f2d11";      # uuidgen, once
    uidNumber = 20001;                  # who owns her files
    email = "alice@example.com";
    displayName = "Alice";
    groups = [ "family" "operators" ];
    initialPasswordFile = "/run/secrets/alice-initial";
  };
};
```

People you declare are config's; everyone else is managed in Authentik and
left alone. `firn-users.service` applies them on every deploy and every 5
minutes, logging each correction. A problem with one person doesn't stop the
others; it fails the unit, and with it the deploy's report.

| | Config owns it | Left to people |
|---|---|---|
| ID, uid number, username, existence | always | |
| Email, display name | when set | when `null` |
| Groups | the full set; anything else is taken away | |
| Password | `initialPasswordFile`, once at creation | afterwards, with MFA and sessions |
| Deactivation | | an admin's, in Authentik |

- **The ID is permanent.** Apps know the person by it, so a rename keeps
  their accounts and a database rebuilt from nothing still has the same
  people. Any UUID version works. Changing it fails.
- **The uid number owns their files**, on shares and wherever Authentik's
  LDAP is read; see [uid and gid numbers](#uid-and-gid-numbers).
- **People can't change what config owns** in their settings: the username,
  and email and display name when set. An admin's edits are put back.
- **A deactivated person stays deactivated**, whatever config says. Root can
  undo it: `firn-users unlock <name>`.
- **Marked in the UI** by the attribute `nixos-firn-managed`. It's for
  reading only; who is owned is recorded in Authentik's database, schema
  `firn`.
- **Deleting a declared person or group is refused** in the UI (through
  firn's nginx; it guards against a click, not against an admin with the
  API). Deleted another way, they come back: a person with the same ID, no
  password, and still deactivated if they were; a group without the members
  config doesn't declare.

### Someone who already exists

Declaring an account that exists takes it over only if the ID and everything
else declared, groups included, already match. Otherwise that person is
skipped, the differences are listed, and nothing of theirs changes.
`firn-users show <name>` prints an account as config, and `firn-users
show-group <name>` a group. `firn-users list` shows everyone and who
manages them.

### uid and gid numbers

Every person and group in Authentik has a number, as Linux and file shares
know them: `uidNumber` for people (also their own group's), `gidNumber` for
groups. They're kept in Authentik as attributes, which its LDAP outpost
hands out.

- **Declared people and groups have theirs in config**, from 20000-28999,
  each once; the build error for a missing one names the next free one.
- **29000-29999 is for what firn and stratus ship**: `firn_admin` 29000,
  `firn_members` 29001, `firn_inviters` 29002.
- **Everyone else is given one** from 30000 up: when they join, or from
  `firn-users` within minutes.
- **A number is never given twice**, even after its owner is deleted:
  files may still carry it. firn refuses a number in config it gave to
  someone else, and reports two accounts holding the same one.
- **Taking over** someone or a group keeps the number they were given:
  `firn-users show <name>` and `firn-users show-group <name>` print it.

### Removing someone

Take them out of config and they're disabled, which ends their sessions.
Nothing else changes: groups, MFA and data stay.

- **Declared again:** enabled, and config applies.
- **Enabled by an admin instead:** theirs from then on, as they were.
- **More than `maxUserRemovals` at once:** none is disabled, and the unit
  fails.

### Groups

A declared group keeps its name and whether it makes its members admins
(directly, or by being inside an admin group). Its other members are managed
in Authentik. Making a group with members an admin group is refused while
config doesn't declare all of them in it. A group removed
from config is left as it is, admin rights included.

### Built-in accounts

Accounts the system relies on rather than people: an admin account, or one a
service signs in with.

```nix
services.firn.authentik.users.backup-agent = {
  id = "2b4e8f1a-7c3d-4e9b-a1f0-5d6c7b8a9e0f";
  uidNumber = 20002;
  builtIn = true;
  passwordFile = "/run/secrets/monitor";
  usedBy = [ "the dashboard" ];
};
```

- **Made on the first deploy**, with or without a password, so nothing can
  take its name or ID first.
- **Never taken over.** If an account already has its username, ID or email
  address, the deploy fails and names it.
- **The password is always `passwordFile`'s.** One changed in Authentik is
  set back within minutes. Without `passwordFile`, no password works.
- **`usedBy`** names what signs in with it. While it isn't empty, the build
  fails until `passwordFile` is set.
- Otherwise like a declared person: locks stay, deleting it is refused, and
  deleted another way it comes back with the same ID and its password.

### What firn ships

firn ships one account and two groups, with fixed names, IDs and numbers:

| | Number | What it is |
|---|---|---|
| `firn_admin` | 29000 | The superuser, in `authentik Admins`. A built-in account: dormant until `passwordFile` is set |
| `firn_members` | 29001 | Everyone who may sign in ([Joining](#joining-and-signing-in)) |
| `firn_inviters` | 29002 | People who may invite |

Set `passwordFile`, `usedBy`, `email` and `displayName` on `firn_admin`;
the build fails if its ID, number, groups or kind change, `mkForce`
included. The same goes for the groups' numbers and admin flag.

Names starting with `firn` (any case, `firnadmin` and `firn-x` alike) are
for what firn ships, and `stratus` for what [stratus](https://github.com/fortesoft-co/nixos-stratus)
ships. Declaring one fails the build, the join form refuses one, and an
account or group made in Authentik with one fails `firn-users.service`,
naming it. New releases can add accounts without colliding with anyone's.

### Reserved usernames

`reservedUsernames` holds names for accounts config will make later. An
account outside config with one of them fails the unit, naming it.

### Roles given in Authentik

Config doesn't manage Authentik's roles. When a declared person or group
has one, given to them directly or through a group, firn reports it once,
as a `NOTE` in the unit's log, and `firn-users list` shows it while it lasts.
Nothing is removed.

## Joining and signing in

```nix
services.firn.authentik = {
  groups.git-users.gidNumber = 20102;
  joining.offeredGroups = [ "git-users" ];   # what an invitation may give
  users.alice.groups = [ "firn_members" ];        # declared people who sign in
};
```

firn declares two groups, `firn_members` and `firn_inviters`.

- **Only members sign in.** After the right password, anyone outside
  `firn_members` who isn't an Authentik admin is stopped, before MFA. Declared
  people need `firn_members` in their groups; the build warns about one who
  doesn't. Taking someone out of `firn_members` stops their sign-in without
  locking the account.
- **Invitations** (`joining.mode = "invite"`, the default). In the admin
  interface, *Directory → Invitations*: pick the `join` flow, optionally
  with fixed data `{"groups": ["git-users"]}`, and send the link. The person
  picks a username, name, email and password (at least
  `minPasswordLength` characters) and gets a permanent ID. They join
  `firn_members` and the invitation's groups. With MFA enforced they set up a
  second factor before they're signed in. No email server needed.
- **Who can invite.** Authentik admins, and people in `firn_inviters`: the group
  gives the right to see, make and delete invitations and nothing else.
  firn sets that role's rights back if they're changed in Authentik.
- **What an invitation can't do.** Give a group outside `offeredGroups`
  (never an admin group), set anything but `username`, `name`, `email` and
  `groups`, or outlive its inviter's right to invite. Each works once, for
  at most `inviteDays` (14): one made otherwise is changed within minutes,
  and refused if it's used before then. The form refuses usernames and
  emails that are taken (in any case), declared or reserved, Authentik's
  own (`akadmin`, `ak-…`), and usernames an app still has an account
  under ([app access](app-access.md) lists them).
- **Closed** (`joining.mode = "closed"`): only admins add people. The join
  flow, every invitation and the inviters' rights are removed.

Someone who joined is managed in Authentik. To have config own them,
declare them with the ID `firn-users show <name>` prints.

### Reset links

For someone who forgot their password or lost their second factor: in the
admin interface, open the person and *Create recovery link*, then send it
to them. The link sets a new password, removes their second factors and,
with MFA enforced, has them set up a new one before signing them in. A
link works once; *Token duration* sets how long it's valid. Until an email
server is set up, this is how people get back in.

## User IDs apps see

OIDC apps know each person by the ID Authentik sends (`sub`): the
person's ID, kept in Authentik as the attribute `upn`. Declared people have
the `id` config gives them; anyone else gets a new one when they first sign
in to an app, or from `firn-users` within minutes. It never changes, so a
rebuilt database with the same declared IDs is recognized by every app.

A new person under an old username gets a new ID, so an app that matches
people by ID never hands them the previous owner's account.

## LDAP

For apps that only speak LDAP, and hosts that show people and groups as
their own (sssd, so files on shares have owners):

```nix
services.firn.authentik = {
  ldap = {
    enable = true;
    baseDn = "dc=example,dc=com";
    tokenKeyFile = "/run/secrets/authentik-ldap-token";   # openssl rand -hex 32
    searchAccounts = [ "ldap-search" ];
    groups = [ "files" ];               # who binds as themselves
  };
  users.ldap-search = {
    id = "0b5c7d9e-1f2a-4b3c-8d4e-5f6a7b8c9d0e";
    uidNumber = 20010;
    builtIn = true;
    passwordFile = "/run/secrets/ldap-search";
    usedBy = [ "sssd" ];
  };
};
```

People are under `ou=users,<baseDn>` as `cn=<username>`, groups under
`ou=groups,<baseDn>`, each with its [uid or gid number](#uid-and-gid-numbers).

- **Search accounts look everyone up.** Built-in accounts, so their
  password is always the file's. They see every person and group, and are
  the only ones who can: the role `firn-ldap-search` is held by exactly
  them, set back if changed in Authentik. They need no `firn_members` and no
  second factor.
- **People in `groups` bind as themselves**, for apps that check a
  password over LDAP: members only, never someone disabled. They see only
  themselves. With `mfa.enforce`, they add their authenticator code after
  the password (`password;123456`); someone with only a passkey can't bind,
  and a search account's password must not contain `;`.
- **The rest of the login stays as it is.** Binds go through a sign-in
  flow of their own, `firn-ldap`.
- **This host only.** The outpost listens on `127.0.0.1:3389` (and LDAPS on
  `127.0.0.1:6636`): a bind sends the password unencrypted.

## MFA

`mfa.enforce` requires a second factor on every login through the default
flow. People without one are walked through enrolling one of `methods`
(passkeys and security keys, authenticator apps) at their next login.
Recovery codes are accepted as a second factor (`recoveryCodes`); people
create them in their settings once they have another. API tokens are
unaffected.

## Going public

A public login takes Cloudflare credentials for the tunnel and a public
name. Your domain's DNS has to be on Cloudflare.

```nix
services.firn.tunnelConfig.cloudflare.tunnel = {
  accountIdFile = "/run/secrets/cloudflare-account-id";
  apiTokenFile = "/run/secrets/cloudflare-tunnel";
};

services.firn.authentik.dashboard.publicDomain = "auth.example.com";
```

The token needs *Account › Cloudflare Tunnel › Edit*, *Zone › DNS › Edit*
and *Zone › Zone › Read*. It can be the one for certificates, or a separate
one: see [tunnel](tunnel.md).

On the next deploy, with no dashboard visits:

1. **The tunnel sets itself up.**
   [nixos-cloudflared](https://github.com/fortesoft-co/nixos-cloudflared)
   finds the tunnel named after the host, or creates it, keeps its token
   root-only and hands it to `cloudflared` as a systemd credential.
2. **Authentik joins it** as a [public site](web.md#public-sites):
   `auth.example.com` is added to the tunnel's ingress, pointed at nginx
   over HTTPS.
3. **The public record appears**: a proxied CNAME to the tunnel, in
   whichever of your zones holds the name.
4. **The LAN takes the short way.** [dns](dns.md) answers
   `auth.example.com` with this host, and nginx serves both paths with the
   same certificate.

```
                     ┌─ outside ─ Cloudflare ─ tunnel ─┐
browser ─ auth.example.com                             ├─ nginx (TLS) ─ Authentik
                     └─ LAN ─ dnsmasq says "this host" ┘
```

- **One login name everywhere.** `auth.lan.example.com` redirects to
  `auth.example.com`, because passkeys are bound to the name they were
  registered on.
- **Admin stays home.** Requests through the tunnel carry Cloudflare's
  `CF-Connecting-IP`, which clients can't set, and can't load
  `/if/admin/`. Login, user settings and app sign-ins work from anywhere.
  nginx takes the client address from that header, so Authentik's logs and
  reputation checks see real IPs.
- **Guessing is slow.** Every sign-in step goes through the flow executor
  (`/api/v3/flows/executor/`), and apps trade codes at the token endpoint
  (`/application/o/token/`): both are on firn web's `strict`
  [rate limit](web.md#rate-limits), 30 requests a minute per address after
  a burst of 20. The LAN isn't counted.
- **Clients follow.** `url` becomes `https://auth.example.com`.
- **No inbound ports**: the tunnel connects out.

Turn on `mfa.enforce` before going public.

## Anything else

- **`settings`** is Authentik's whole `config.yml`, merged over the typed
  shorthands (`email`, `database`). Never put secrets there.
- **`environment`** sets non-secret environment variables; secrets go in
  `secrets`, or a ready-made `environmentFile` when `secrets` is empty.
- **`blueprints`** adds your own blueprints, as Nix attrsets (checked at
  build) or YAML files. Each needs the label
  `blueprints.goauthentik.io/instantiate: "true"` to apply.
- **`email`** configures SMTP; the password goes in
  `secrets.AUTHENTIK_EMAIL__PASSWORD`.

## Options

Every option, with its type, default and example, is in the
[options reference](reference/authentik.md), grouped by the file that
declares it.
