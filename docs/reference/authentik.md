# authentik: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.authentik`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [authentik](../authentik.md).

| File | Options | Units and commands |
|---|---|---|
| [blueprints](#blueprints) | 1 | 0 |
| [dashboard](#dashboard) | 5 | 0 |
| [delete-guard](#delete-guard) | 0 | 2 |
| [directory-source](#directory-source) | 13 | 6 |
| [enrollment](#enrollment) | 7 | 0 |
| [forward-auth](#forward-auth) | 6 | 0 |
| [gate-groups](#gate-groups) | 0 | 1 |
| [mfa](#mfa) | 3 | 0 |
| [oidc](#oidc) | 8 | 1 |
| [outposts](#outposts) | 8 | 1 |
| [secrets](#secrets) | 7 | 1 |
| [server](#server) | 13 | 1 |
| [users](#users) | 9 | 3 |

## blueprints

[`modules/authentik/blueprints.nix`](../../modules/authentik/blueprints.nix)

### `blueprints`

Custom authentik blueprints, keyed by filename (without .yaml). Each
value is either a path to a YAML file or (preferred) a Nix attrset
rendered to YAML — so the config lives in Nix and is validated at build.
Blueprints are auto-discovered and applied on startup (and re-applied
periodically); use them to declaratively define applications, providers
(proxy/LDAP/OIDC), outposts, flows, users, groups, brands. The module
assembles these with the system blueprints into blueprints_dir. Each
blueprint needs
  metadata.labels."blueprints.goauthentik.io/instantiate" = "true"
to auto-apply. Schema: https://goauthentik.io/blueprints/schema.json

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

Authentik's own admin web UI. Local access is automatic when
firn web + firn dns are on the host (an "auth" subdomain is
registered on port 80). nginx proxies to authentik's HTTP listener
(loopback:9000); the external scheme follows X-Forwarded-Proto. Public
access is via dashboard.publicDomain (cloudflared) — authentik's own
login gates the admin UI.

- Type: submodule
- Default: `{ }`

### `dashboard.domain`

server_name for the authentik admin UI nginx vhost. When null
and firn dns (services.firn.dns) is enabled, this defaults to
"auth" under the internal zone (auth.<internalDomain>) — so a
homelab running firn dns only needs services.firn.authentik.enable, no
explicit domain. Set explicitly to override the auto-derived
subdomain. Requires firn web on the host (the admin UI
is fronted by nginx on the shared port 80, not by upstream's
services.authentik.nginx, which this module leaves off). nginx
proxies to authentik's HTTP listener (loopback:9000) so the
external scheme is driven by X-Forwarded-Proto (http on port 80,
https if the vhost is later TLS-fronted) — see the adminVhost
comment in firn authentik.nix for why :9000 not :9443.

- Type: null or string
- Default: `null`

### `dashboard.publicDomain`

Public name for Authentik's login, the same inside and out
(split horizon), e.g. auth.example.com:

- a TLS vhost for it on firn web (ACME, DNS-01);
- with firn dns on this host, a local record pointing it here,
  so LAN clients never leave the LAN;
- a cloudflared ingress reaching that vhost over HTTPS;
- the local dashboard.domain redirects to it, so passkeys,
  which are bound to one hostname, work everywhere;
- services.firn.authentik.url defaults to https://<it>.

Requests that arrive through the tunnel (they carry
Cloudflare's CF-Connecting-IP header, which clients cannot
set) can't load the admin interface (/if/admin/); login, user
settings and app sign-ins work from anywhere. nginx takes the
client address from that header for Authentik's logs and
reputation checks. Pair it with services.firn.authentik.mfa.

- Type: null or string
- Default: `null`
- Example: `"auth.example.com"`

### `dashboard.tls`

Serve the local admin UI vhost (dashboard.domain) over TLS
with an ACME certificate (services.firn.web.vhosts.<domain>.tls).
Recommended: it carries logins and OIDC traffic. The derived
services.firn.authentik.url follows the vhost's scheme.

- Type: boolean
- Default: `false`

### `url`

Base URL browsers and OIDC clients reach Authentik at, without a
trailing slash. Issuer and discovery URLs of oidcClients are built
from it: <url>/application/o/<slug>/. Defaults to
http(s)://<dashboard.domain> when the admin UI has a local domain,
https when that vhost has TLS.

- Type: null or string
- Default: `null`
- Example: `"https://auth.lan.example.com"`

## delete-guard

[`modules/authentik/delete-guard/default.nix`](../../modules/authentik/delete-guard/default.nix)

Makes `firn-authentik-delete-check.socket`, `firn-authentik-delete-check@.service`.

## directory-source

[`modules/authentik/directory-source/default.nix`](../../modules/authentik/directory-source/default.nix)

Makes `authentik-directory-prune.service`, `authentik-directory-prune.timer`, `authentik-directory-source-setup.service`, `authentik-subject-map.service`, `authentik-subject-map.timer`, `firn-authentik-reset-user` (command).

### `directorySource.baseDn`

Base DN of the directory. Defaults to services.firn.directory.baseDn
when that module is enabled on this host.

- Type: string
- Example: `"dc=example,dc=com"`

### `directorySource.bindPasswordFile`

Runtime path to a file holding the bind account's password,
readable by root. It reaches only the unit that stores it in
Authentik, as a systemd credential; with services.firn.directory on
this host it is also the account's managed password there.

- Type: absolute path to a runtime secret file (a string, outside the Nix store)

### `directorySource.bindUser`

Directory account Authentik binds as (uid under ou=people). With
services.firn.directory on this host the account is declared there
automatically, in lldap_password_manager when passwordWriteback is
on (lldap_strict_readonly otherwise).

- Type: string
- Default: `"authentik"`

### `directorySource.enable`

Whether to enable syncing users and groups from an LDAP directory. With
services.firn.directory on the same host the connection is
configured for you, including Authentik's own bind account there
.

- Type: boolean
- Default: `false`
- Example: `true`

### `directorySource.idAttribute`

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

- Type: null or string
- Default: `"entryUUID"`

### `directorySource.name`

Display name of the LDAP source in Authentik.

- Type: string
- Default: `"Directory"`

### `directorySource.passwordWriteback`

Write password changes made in Authentik back to the directory, so
the directory stays the source of truth for passwords too.

- Type: boolean
- Default: `true`

### `directorySource.removeDeletedUsers.enable`

Remove an Authentik user once their directory account is gone, so
the directory decides who exists: removing someone there removes
them here too (sessions, MFA devices, consents). Checked every
interval by authentik-directory-prune.service. Only users that came
from this source are considered, and superusers are never removed.
To lock someone out but keep their account, deactivate them in
Authentik instead; deleting a user only in Authentik doesn't
remove them, the next sync brings them back.

- Type: boolean
- Default: `true`

### `directorySource.removeDeletedUsers.interval`

How often to check, as a systemd time span.

- Type: string
- Default: `"10min"`

### `directorySource.removeDeletedUsers.maxPerRun`

Most users one run may remove. A run that would remove more removes
none and fails the unit instead: a directory answering with far
fewer users than before is more likely misconfigured or damaged
than emptied on purpose. The search failing, or finding no users
at all, is refused the same way.

- Type: positive integer, meaning >0
- Default: `5`

### `directorySource.slug`

Slug of the LDAP source in Authentik (its stable identifier).

- Type: string
- Default: `"directory"`

### `directorySource.subjectMap`

File listing, one user per line, "<old ID> <new ID>": the hashed ID
an app may know a directory user by, and the directory ID OIDC
clients send instead. Written by authentik-subject-map.service from
the directory itself, so it is complete before the sync switches a
user over; refreshed every 10 minutes, and only rewritten when it
changes. App-side modules watch it and link each
account to its new ID. Mode 0644; it holds no secrets or usernames.

- Type: string
- Read-only
- Default: `"/run/firn-authentik/subject-map"`

### `directorySource.url`

LDAP server URI. Defaults to the local services.firn.directory
listener when that module is enabled on this host.

- Type: string
- Example: `"ldap://127.0.0.1:3890"`

## enrollment

[`modules/authentik/enrollment.nix`](../../modules/authentik/enrollment.nix)

### `enrollment.accessGroup`

Directory group whose members may log in. Declared in the
directory by this module; invited accounts join it.

- Type: string
- Default: `"members"`

### `enrollment.enable`

Whether to enable new accounts through Authentik, created in the directory
(services.firn.directory with enrollment on the same host, and
directorySource). An admin creates an invitation in the admin UI
(Directory → Invitations, flow `slug`) and sends its link; following
it, the person picks a username and password and lands in
accessGroup plus any groups the invitation lists in its fixed data
as `groups` (each must be in grantableGroups).

Turning this on gates every login on accessGroup: existing users must
be members of it (declare it in services.firn.directory.users), or
they're told their account awaits approval. Superusers (akadmin) are
exempt.

- Type: boolean
- Default: `false`
- Example: `true`

### `enrollment.grantableGroups`

Further groups an invitation may give (fixed data
`{"groups": ["git-users"]}`). Must be declared in
services.firn.directory.groups.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "git-users"
  ]
  ```

### `enrollment.pendingMessage`

Shown when someone outside accessGroup logs in.

- Type: string
- Default: `"Your account is waiting for approval."`

### `enrollment.signup`

Also let people sign up without an invitation, through a "Sign up"
link on the login page. Their accounts are created in the directory
with no groups, and can't log in until an admin adds them to
accessGroup (in the directory's admin UI).

- Type: boolean
- Default: `false`

### `enrollment.slug`

Slug of the enrollment flow, the one invitations point at.

- Type: string
- Default: `"firn-enrollment"`

### `enrollment.title`

Heading of the enrollment flow.

- Type: string
- Default: `"Create your account"`

## forward-auth

[`modules/authentik/forward-auth.nix`](../../modules/authentik/forward-auth.nix)

### `apps`

Applications registered for authentik proxy forward auth. Each app
auto-generates a ProxyProvider + Application in authentik via a
blueprint (applied on every boot), and is assigned to the proxy
outpost. No admin UI step needed — the blueprint is the source of
truth. Requires outposts.proxy.enable + outposts.proxy.tokenKeyFile.

- Type: attribute set of (submodule)
- Default: `{ }`

### `apps.<name>.groups`

Groups allowed through the gate; members of any of them pass,
everyone else gets Authentik's "access denied" page. Empty =
every user who can log in. Groups declared in
services.firn.directory are waited for, until the sync
brings them; any other must exist in Authentik.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "admins"
  ]
  ```

### `apps.<name>.host`

External host URL for the app (e.g.
"http://my-app.lan.example.com"). Used as the proxy provider's
external_host — the URL users access the app at, and the
server_name nginx matches for the auth_request subrequest.

- Type: string

### `apps.<name>.internalHost`

Internal backend URL for the app (e.g.
"http://127.0.0.1:8080"). Only used in proxy mode (the
outpost itself proxies traffic). Leave null for forward_auth
mode (nginx proxies, the outpost only handles auth_request).

- Type: null or string
- Default: `null`

### `apps.<name>.metaLaunchUrl`

Launch URL for the app in authentik's app launcher. Defaults to
the host URL.

- Type: null or string
- Default: `null`

### `apps.<name>.mode`

Proxy provider mode. `forward_single` is the standard nginx
auth_request pattern (one subdomain per app). `forward_domain`
is for wildcard/domain-level forward auth. `proxy` makes the
outpost itself proxy traffic to internalHost (no nginx needed).

- Type: one of "forward_single", "forward_domain", "proxy"
- Default: `"forward_single"`

## gate-groups

[`modules/authentik/gate-groups/default.nix`](../../modules/authentik/gate-groups/default.nix)

Makes `authentik-gate-groups.service`.

## mfa

[`modules/authentik/mfa.nix`](../../modules/authentik/mfa.nix)

### `mfa.enforce`

Whether to enable requiring a second factor on every login through the default
authentication flow. Users without one are asked to enroll one of
`methods` on their next login. API tokens are unaffected.

- Type: boolean
- Default: `false`
- Example: `true`

### `mfa.methods`

Factors offered at enrollment and accepted at login: webauthn
(passkeys, security keys, platform authenticators) and totp
(authenticator apps).

- Type: non-empty (list of (one of "webauthn", "totp"))
- Default:

  ```nix
  [
    "webauthn"
    "totp"
  ]
  ```

### `mfa.recoveryCodes`

Accept static recovery codes as the second factor. Users create
them in their settings (MFA devices) once they have a primary
factor; they are not offered as the only factor at enrollment.

- Type: boolean
- Default: `true`

## oidc

[`modules/authentik/oidc/default.nix`](../../modules/authentik/oidc/default.nix)

Makes `authentik-provider-secret-setup.service`.

### `oidcClients`

OIDC applications, keyed by slug. Each gets a confidential OAuth2
provider (scopes openid, email, profile; signed with Authentik's
self-signed key) and an Application, through a generated blueprint,
and its client secret is kept equal to clientSecretFile. The issuer
is <url>/application/o/<slug>/, and the app reads clientSecretFile
too; for an app on another host, hand it the same secret there.

- Type: attribute set of (submodule)
- Default: `{ }`

### `oidcClients.<name>.clientId`

OAuth2 client ID the app presents.

- Type: string
- Default: `"‹name›"`

### `oidcClients.<name>.clientSecretFile`

Runtime path to a file holding the client secret, readable
by root. authentik-provider-secret-setup sets it on the
provider, getting it as a systemd credential; the app
reads the same file.

- Type: absolute path to a runtime secret file (a string, outside the Nix store)

### `oidcClients.<name>.groups`

Groups allowed to use the application; members of any of
them pass. Empty = every user. Groups declared in
services.firn.directory are waited for, until the sync
brings them; any other must exist in Authentik.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "git-users"
  ]
  ```

### `oidcClients.<name>.launchUrl`

URL the app launcher opens.

- Type: null or string
- Default: `null`

### `oidcClients.<name>.name`

Display name of the application in Authentik's launcher.

- Type: string
- Default: `"‹name›"`

### `oidcClients.<name>.redirectUris`

Allowed redirect URIs, matched exactly.

- Type: non-empty (list of string)

### `providerSecrets`

OAuth2 provider client secrets to enforce, keyed by provider NAME —
each value is the runtime path of a file holding the raw client secret.
A boot-time oneshot (authentik-provider-secret-setup) waits for the
provider to exist (declare it via services.firn.authentik.blueprints, or make
it in the UI) and overwrites its client_secret with the file's value
— the outpost-token pattern: the file is the single source of
truth for authentik AND the consumer app, so no UI copy step exists.
Consumer units should order after
authentik-provider-secret-setup.service.

- Type: attribute set of absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `{ }`

## outposts

[`modules/authentik/outposts/default.nix`](../../modules/authentik/outposts/default.nix)

Makes `authentik-outpost-setup.service`.

### `openFirewall`

Open the firewall for the LDAP outpost (3389) when it is enabled and
LAN-bound. The authentik server (9000/9443) binds loopback and is
fronted by firn web on port 80 (opened there), so no extra
firewall hole is needed for the admin UI. Disable if you tunnel
everything.

- Type: boolean
- Default: `true`

### `outposts`

Authentik outposts. The proxy outpost serves nginx forward auth
(auth_request) for web apps; the LDAP outpost serves apps that
authenticate via LDAP. Each enabled outpost needs a token key —
declare it via outposts.<name>.tokenKeyFile (a runtime file holding
the raw key). The module auto-provisions the outpost + token in
authentik's database on every boot via an `ak shell` oneshot, so no
admin UI step is needed and the setup is reprovision-safe.

- Type: submodule
- Default: `{ }`

### `outposts.ldap.enable`

Whether to enable the authentik LDAP outpost.

- Type: boolean
- Default: `false`
- Example: `true`

### `outposts.ldap.listen`

Listen address for the LDAP outpost. Apps that sign people
in over LDAP bind here. The default 0.0.0.0:3389
exposes it on the LAN — gate it via firewall or bind loopback +
a tunnel for apps that don't run on this host. Port 3389 avoids
the privileged 389.

- Type: string
- Default: `"0.0.0.0:3389"`

### `outposts.ldap.tokenKeyFile`

Runtime path to a file containing the raw outpost token key. Same
convention as outposts.proxy.tokenKeyFile. Required when
outposts.ldap.enable is true.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `outposts.proxy.enable`

Whether to enable the authentik proxy outpost.

- Type: boolean
- Default: `false`
- Example: `true`

### `outposts.proxy.listenHTTP`

Listen address for the proxy outpost HTTP server. nginx
auth_request subrequests hit this. The default binds IPv4
loopback — nginx (on the same host) reaches it; the browser
reaches it via the /outpost.goauthentik.io/ location on the
app vhost.

- Type: string
- Default: `"127.0.0.1:9005"`

### `outposts.proxy.tokenKeyFile`

Runtime path to a file containing the raw outpost token key. The
module auto-provisions the outpost + token in authentik's
database on every boot via an `ak shell` oneshot, setting the
token key to this value — no admin UI step needed and
reprovision-safe (the key comes from the file, not
auto-generated). Generate with e.g. `openssl rand -hex 32`
and keep it in your secrets tool. Required when
outposts.proxy.enable is true.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

## secrets

[`modules/authentik/secrets.nix`](../../modules/authentik/secrets.nix)

Makes `authentik-secrets.service`.

### `bootstrap`

One-time bootstrap of the akadmin user (skips the /setup flow). Read by
authentik only on the first startup while no admin exists; afterwards
ignored (manage the admin via the UI/API/blueprints). For ongoing
declarative config (apps, providers, flows, outposts), use
services.firn.authentik.blueprints.

- Type: submodule
- Default: `{ }`

### `bootstrap.email`

Email for the akadmin user, seeded on first start (while no admin
exists). Non-secret — stored in the Nix store. Set together with a
password to skip the /setup flow and pre-create the admin.

- Type: null or string
- Default: `null`

### `bootstrap.passwordFile`

Runtime path to a file containing the plaintext akadmin password
(mapped to AUTHENTIK_BOOTSTRAP_PASSWORD, read only on first
start). Mutually exclusive with passwordHashFile. The value is
assembled into the root-only env file at runtime — never the
Nix store.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `bootstrap.passwordHashFile`

Runtime path to a file containing a pre-hashed akadmin password (the
value of AUTHENTIK_BOOTSTRAP_PASSWORD_HASH). Preferred over
passwordFile. Generate the hash with the upstream `ak` helper
(e.g. `ak hash_password`). Mutually exclusive with passwordFile.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `bootstrap.tokenFile`

Runtime path to a file containing an API token for akadmin
(AUTHENTIK_BOOTSTRAP_TOKEN), seeded on first start. Lets you drive
authentik via API/Terraform after bootstrap without a GUI login.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `environmentFile`

Path to a pre-existing environment file (systemd EnvironmentFile format)
— the escape hatch for another secrets backend. Used only when
services.firn.authentik.secrets is empty (otherwise the module's assembled env file
is used). Provide AUTHENTIK_SECRET_KEY (and any other required vars) in it.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `secrets`

Secrets injected as environment variables at runtime. Each attribute
maps an env var name (as authentik expects it, e.g.
AUTHENTIK_SECRET_KEY, AUTHENTIK_EMAIL__PASSWORD) to the runtime path
of a file holding the raw value, from any secrets tool (agenix,
sops-nix, ...). The module assembles them into a single root-only
environment file consumed by services.authentik.environmentFile, so
the values never reach the Nix store.

AUTHENTIK_SECRET_KEY is mandatory (authentik won't start without it);
generate one with `openssl rand -base64 60`.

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

Makes `authentik-state-dir.service`.

### `database`

Database configuration shorthand.

- Type: submodule
- Default: `{ }`

### `database.create`

Let this module provision a local postgresql database + user via
services.authentik.createDatabase. Set false to use an external
database (configure settings.postgresql yourself via
services.firn.authentik.settings). The local postgres data lives at
services.postgresql.dataDir (default /var/lib/postgresql) —
relocate it separately if you need it on an external drive; this
option does not manage the postgres data directory.

- Type: boolean
- Default: `true`

### `email`

Email shorthand → settings.email. The SMTP password is a secret —
declare it via services.firn.authentik.secrets.AUTHENTIK_EMAIL__PASSWORD (the env
var authentik reads for the password).

- Type: open submodule of (attribute set)
- Default: `{ }`

### `email.from`

From address for authentik email.

- Type: string
- Default: `"authentik@localhost"`

### `email.host`

SMTP host.

- Type: string
- Default: `"localhost"`

### `email.port`

SMTP port.

- Type: 16 bit unsigned integer; between 0 and 65535 (both inclusive)
- Default: `25`

### `email.use_ssl`

Use implicit TLS (SMTPS) for SMTP.

- Type: boolean
- Default: `false`

### `email.use_tls`

Use STARTTLS for SMTP.

- Type: boolean
- Default: `false`

### `email.username`

SMTP username. The password is NOT set here — declare it via
services.firn.authentik.secrets.AUTHENTIK_EMAIL__PASSWORD.

- Type: null or string
- Default: `null`

### `enable`

Whether to enable Authentik identity provider.

- Type: boolean
- Default: `false`
- Example: `true`

### `environment`

Non-secret environment variables for the authentik server/worker/migrate
(written to the Nix store — do NOT put secrets here). Applied via systemd
Environment, not the env file (which is secrets only). Bootstrap email
(AUTHENTIK_BOOTSTRAP_EMAIL) is added here automatically.

- Type: attribute set of string
- Default: `{ }`

### `settings`

Freeform authentik config, rendered to /etc/authentik/config.yml and
deep-merged with the typed shorthands below (email, database). This is
the full escape hatch — any key from authentik's config reference can
be set here and never lags upstream. Typed shorthands are merged
underneath, so keys here win on leaf conflicts. Never put secrets here
(the Nix store is world-readable) — use services.firn.authentik.secrets.

- Type: attribute set
- Default: `{ }`

### `stateDir`

Where Authentik's files live (media, certificates; its database is
separate, see services.firn.authentik.database). Anything but
/var/lib/authentik is bind-mounted there, with a static authentik
user instead of upstream's DynamicUser; data already in
/var/lib/authentik (or /var/lib/private/authentik) is copied over
once. The parent must be mounted by the host.

- Type: string
- Default: `"${services.firn.stateDir}/authentik", or "/var/lib/authentik" when that is null`

## users

[`modules/authentik/users/default.nix`](../../modules/authentik/users/default.nix)

Makes `firn-users.service`, `firn-users.timer`, `firn-users` (command).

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

### `maxUserRemovals`

Most people that removing them from users may disable at once. When
more are gone none is disabled and firn-users.service fails, so a
broken config can't lock everybody out.

- Type: unsigned integer, meaning >=0
- Default: `5`

### `users`

People config owns, keyed by username. Everyone else is managed in
Authentik and left alone. Someone removed from here is disabled, not
deleted.

- Type: attribute set of (submodule)
- Default: `{ }`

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

Runtime path to a file holding the first password, readable
by root. Set only when the person is first created; after
that it's theirs. It reaches the unit as a systemd
credential. null = no password: an admin sends a reset link.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`
