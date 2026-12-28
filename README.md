# nixos-firn

**firn** */fɪərn/* *(n.)* — packed snow on its way to becoming glacier ice.
Here: **F**oundational **I**dentity, **R**outing, and **N**etworking. The
layer you build on, that does TLS, single sign-on, MFA and a public login, and
never once made you click through an admin panel to get there.

nixos-firn is a self-hosted web gateway for NixOS: split-horizon DNS, an nginx
vhost registry with real certificates, and Authentik single sign-on with the
people declared in config. Each part is a NixOS module that works alone and wires itself to the
others when they share a host. Declare it, deploy it, and every service gets a
name, a certificate and a login. It works on its own: bring whatever apps you
like.

> **Status:** pre-1.0. Options may still change between commits. Tested against
> nixos-unstable.

## What you get

- **Names for everything.** dnsmasq serves an internal zone (`*.lan.example.com`)
  on your LAN, answers every other name you serve too, public or not, and
  forwards the rest upstream. The same hostname works inside and out without
  a trip through the internet, and only local networks may ask.
- **Real certificates, even for LAN-only names.** ACME DNS-01 gets publicly
  trusted certificates for internal names. No private CA to install, no port 80
  open to the world.
- **A vhost registry.** A service adds one entry (`host`, `port`, `tls = true`)
  and gets an nginx vhost with TLS, HTTP→HTTPS redirects, WebSockets, basic auth
  or SSO, whichever it asks for.
- **Single sign-on, with the people in config.** [Authentik](https://goauthentik.io)
  holds the people and groups you declare, each with an ID that never
  changes, so a database rebuilt from nothing is still recognized by every
  app. Declared passwords are *initial* passwords: after the first login they
  belong to the person, and config never resets them. Everyone else is
  managed in Authentik's admin interface.
- **OIDC clients from config.** Declare a client (redirect URIs, allowed groups)
  and get the provider, the application and its secret, with no admin UI step.
  Apps without their own login can sit behind Authentik's forward auth instead.
- **New people by invitation.** Create an invitation in Authentik's admin UI,
  or let the people you trust do it, and send the link. The person picks a
  username and password and gets the groups the invitation names. No email
  server needed, and no shell on the server.
- **Apps' own accounts follow.** Take someone out of an app's groups, or
  disable them, and their account in the app is blocked within minutes, not
  just their sign-in.
- **MFA, enforced.** One option makes every login require a second factor:
  passkeys and security keys, authenticator apps, and recovery codes. Users
  without one are walked through enrollment at their next login.
- **A public login, automagically.** Name a public domain and nixos-firn does
  the rest:
  - creates a Cloudflare tunnel ingress for it, plus the public DNS record (via
    [nixos-cloudflared](https://github.com/fortesoft-co/nixos-cloudflared));
  - answers the same name locally, so LAN clients never leave the LAN;
  - terminates TLS on both paths with the same certificate;
  - refuses the Authentik admin interface to anything that came through the
    tunnel, while login, user settings and app sign-ins work from anywhere.

  No inbound ports and no port forwarding.

## Secrets never leak

Most NixOS modules hand you a `passwordFile` option and leave the rest to you.
nixos-firn makes guarantees:

- **Nothing secret goes in the Nix store.** Every secret option takes a runtime
  path (`/run/agenix/…`, `/run/secrets/…`). A Nix path literal is rejected at
  evaluation, before it can be copied into the world-readable store.
- **Nothing secret is passed on a command line or in the environment.** Each
  secret reaches exactly the unit that needs it as a systemd credential
  (`LoadCredential=`). systemd reads the root-only source file and hands a copy
  to that unit alone. No other user or service can read it. Where a
  tool only takes a secret as an argument, the module goes around it (an API, a
  private temp file, or a direct database write) rather than passing it.
- **Store paths stay clean.** Generated Authentik blueprints carry no client
  secrets or passwords. Those are set after the blueprints apply, from the
  credentials.

The VM tests check this: they grep the process table and the generated
blueprints for every test secret.

Use any secrets manager that leaves root-only files at runtime:
[agenix](https://github.com/ryantm/agenix), [sops-nix](https://github.com/Mic92/sops-nix),
or a file you put there yourself.

## Modules

| Module | Options | What it does | With the others on the host |
|---|---|---|---|
| [`dns`](docs/dns.md) | `services.firn.dns` | dnsmasq for the internal zone, extra local records, upstream forwarding | Other modules derive their default names from the zone (`auth.lan.example.com`) |
| [`web`](docs/web.md) | `services.firn.web` | nginx vhost registry, ACME DNS-01 certificates, public sites through the tunnel, real client IPs, rate limits, firewall | Admin UIs and forward-auth gates register themselves here |
| [`authentik`](docs/authentik.md) | `services.firn.authentik` | Authentik server, worker and outposts; declared people and groups, OIDC clients, forward-auth apps, LDAP, MFA, invitations, public login | Registers its vhosts, adds tunnel ingress |
| [`appAccess`](docs/app-access.md) | `services.firn.appAccess` | Apps' own accounts follow who may use them: blocks people outside the app's groups or disabled, keeps the names apps hold from newcomers | Reads who is in which group from Authentik; one unit per app, reached through a small adapter |
| [`alerts`](docs/alerts.md) | `services.firn.alerts` | A message when a unit fails and when it recovers, once per streak, through Apprise (ntfy, Matrix, email, …) or a command | Watches the stack's own units, or every service |
| `default` | all of the above | plus [nixos-cloudflared](https://github.com/fortesoft-co/nixos-cloudflared) for the tunnel (off until you enable it) | |

## Quick start

```nix
# flake.nix
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.nixos-firn.url = "github:fortesoft-co/nixos-firn";

  outputs = { nixpkgs, nixos-firn, ... }: {
    nixosConfigurations.gateway = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        # Everything; or pick nixosModules.dns, .web, .authentik, .appAccess, .alerts.
        nixos-firn.nixosModules.default
        ./gateway.nix
      ];
    };
  };
}
```

```nix
# gateway.nix — every *File is a runtime path to a root-only file
{
  security.acme = {
    acceptTerms = true;
    defaults.email = "admin@example.com";
  };

  # Internal zone lan.example.com, answered with this host's LAN address.
  services.firn.dns = {
    enable = true;
    domain = "example.com";
    address = "192.168.1.10";
  };
  networking.nameservers = [ "192.168.1.1" "9.9.9.9" ]; # this host's own DNS

  # Certificates through Cloudflare DNS (any lego DNS provider works).
  services.firn.web.enable = true;
  services.firn.tunnelConfig.cloudflare.dnsTokenFile = "/run/secrets/cloudflare-dns";

  # Single sign-on with MFA, and the people config owns.
  services.firn.authentik = {
    enable = true;
    secrets.AUTHENTIK_SECRET_KEY = "/run/secrets/authentik-secret-key";
    bootstrap = {
      email = "admin@example.com";
      passwordFile = "/run/secrets/authentik-admin";
      tokenFile = "/run/secrets/authentik-api-token";
    };
    dashboard.tls = true; # https://auth.lan.example.com
    mfa.enforce = true;
    groups.family.gidNumber = 20100;
    users.alice = {
      id = "6f1c2b0a-4d1e-4c55-9a53-0b7c1f3f2d11"; # uuidgen, once
      uidNumber = 20001; # who owns her files
      email = "alice@example.com";
      displayName = "Alice";
      groups = [ "firn_members" "family" ];
      initialPasswordFile = "/run/secrets/alice-initial";
    };
  };
}
```

Deploy it, and:

- `https://auth.lan.example.com` is up, with a valid certificate;
- alice exists in Authentik, in the `family` group, with her ID;
- her first login asks her to set up a passkey or an authenticator app.

## Plugging in an app

nixos-firn knows nothing about specific apps: they register themselves. An app
on port 8080 that speaks OIDC:

```nix
{
  # A name and a certificate.
  services.firn.web.vhosts."wiki.lan.example.com" = {
    port = 8080;
    tls = true;
  };

  # A login. Only the family group may use it.
  services.firn.authentik.oidcClients.wiki = {
    clientSecretFile = "/run/secrets/wiki-oidc"; # the app reads the same file
    redirectUris = [ "https://wiki.lan.example.com/oauth/callback" ];
    groups = [ "family" ];
  };
}
```

Apps without a login of their own go behind
[forward auth](docs/authentik.md#apps-without-a-login), and
[app access](docs/app-access.md) keeps an app's own accounts in line with
who may use it. App-specific glue belongs in a small module next to the app, not
in nixos-firn.

## Names

Everything nixos-firn itself puts on a host starts with `firn-`: its systemd
units, its commands, its system users and what it keeps under `/var/lib` and
`/run`. So it's found together, and clashes with nothing else:

```sh
systemctl list-units 'firn-*'
systemctl list-timers 'firn-*'
```

Software with a name of its own keeps it: `authentik.service`,
`nginx.service`, `dnsmasq.service`. What firn adds around one is firn's:
`firn-authentik-secrets.service`. The `names` check holds every unit and
command to this.

## Documentation

- **[A worked example](docs/example.md)**: one host, the whole stack, two
  apps, from the secrets to day-to-day operations.
- **[dns](docs/dns.md)**: the internal zone, local records, why a domain
  you own.
- **[web](docs/web.md)**: vhosts, certificates, public sites, the client's address, rate limits, shaping a vhost.
- **[tunnel](docs/tunnel.md)**: the provider behind your domain, and its
  credentials.
- **[authentik](docs/authentik.md)**: OIDC clients, forward auth, declared
  people and groups, user IDs, invitations, MFA, going public.
- **[app access](docs/app-access.md)**: blocking and held names in the
  apps themselves; the SQL adapter and writing your own.
- **[alerts](docs/alerts.md)**: hearing about failures, once, through
  any service Apprise speaks.
- **[Keeping state](docs/state.md)**: one path for everything the stack
  remembers, and moving a running host onto it.
- **[Options reference](docs/reference/)**: every option of every module,
  generated from the modules, with the file that declares it and the units
  each file makes.

Each page ends with its module's options, or a link to them in the reference.

## Tests

```sh
nix flake check
```

| Check | What it proves |
|---|---|
| `app-access` | People outside the groups are blocked and their sessions revoked, and lifted when back, while an admin's block and accounts made in the app are left alone (and reported once); any one group is enough, and admins may; more blocks than the limit apply none; a missing members file changes nothing; a failed step still publishes held names; dry run changes nothing; an app that can't block is matched by name and has its sessions revoked once; the SQL adapter on sqlite3 and postgres |
| `app-access-authentik` | The lists come from Authentik: a group's members, a group inside it, the admins, and not the disabled; changes made in Authentik reach the app's accounts; apps get the declared ID; someone made in Authentik's UI gets an ID at sign-in to an app, and apps get that one, or from `firn-users` before; names the app holds are refused when joining |
| `state` | Turning on `stateDir` for a running host copies a DynamicUser service's state (its private folder) and app access state once and bind-mounts it back; the service keeps its data; the originals stay; a later start copies nothing |
| `authentik-users` | `firn_admin` and firn's groups have fixed values, kept in config and in Authentik; names starting with `firn` are firn's alone; declared people and groups are made as declared and kept so; built-in accounts keep their file's password and are never taken over; locks are kept, except by root; an ID is never given twice and never changes; renames are recognized by ID; existing accounts are taken over only when everything matches; removed people are disabled, too many at once none; deleting what config declares is refused in the UI, and deleted another way comes back with the same ID; everyone gets an ID; uid and gid numbers are config's for declared people and groups, given from 30000 to everyone else, kept, and never given twice; no password in the store, on a command line or in the journal |
| `authentik-joining` | Only an invitation opens the join flow; inviters can invite and nothing else; the form refuses taken, held and reserved names (firn's prefix too) and a short password; joining makes a member with an ID, a uid number, the invitation's groups and a second factor; an invitation can't give more than it may, nor outlive its inviter's right; only members and admins sign in; a reset link gives a new password and second factor; closed means no joining |
| `authentik-ldap` | The search account sees everyone with their uid and gid numbers; people in the LDAP groups bind with password and code and see only themselves; someone outside the groups, outside `members` or disabled can't; only the search accounts may search everyone, whatever is changed in Authentik; sssd on the host shows people and groups and lets nobody log in; it listens on this host only; no password in the store or on a command line |
| `authentik-oidc` | OIDC clients get the declared IDs, redirect URIs, grants, group bindings and secrets; discovery is served; no secret in the store or the process table |
| `alerts` | A failing unit sends one alert, with its journal lines, through Apprise and a command; failing again sends nothing; the first success says it recovered; scope `firn` leaves other units alone and `all` watches every one, early-boot oneshots included without restarting them; an undelivered alert is retried; alert units never alert about themselves; the Apprise URLs are on no command line and in no journal |
| `dns` | Names are answered whether public or not, exactly, and nothing under them; everything else goes to the host's own DNS servers; LAN and VPN clients may ask, the internet may not, under iptables and nftables and beside systemd-resolved; without a firewall, only own subnets; the host finds its names with dnsmasq down; `tunnelConfig` fills in certificates and tunnel, and refuses half a setup |
| `web` | A public name is answered locally and gets a tunnel ingress; the client's address is believed only from the tunnel's side; a client over a rate limit gets 429, per address, by vhost and path, while the LAN isn't counted; public implies TLS |
| `names` | Every unit and command the modules make starts with `firn-` (no VM) |
| `docs` | Every option of every module is in its page under `docs/` or its generated reference; `docs/reference/` is up to date; every link and heading anchor in the docs resolves (no VM) |
| `authentik-public` | The public name resolves locally; the admin interface is refused through the tunnel only; the local name redirects; logins without a second factor are sent to enrollment |

Each check but `docs` and `names` boots a NixOS VM, so you need KVM.

## License

[AGPL-3.0](LICENSE).
