# app access

`nixosModules.appAccess` · options under `services.firn.appAccess.<name>` ·
[options reference](reference/app-access.md)

[Authentik](authentik.md) decides who can sign in, but most apps keep
accounts of their own, and those have other ways in: API tokens, SSH keys,
app passwords, open sessions. This module keeps an app's accounts in line
with who may use it, one unit per app (`firn-app-access-<name>`), every 10
minutes and whenever someone is added to or removed from one of its groups.

**Who may use an app:** anyone in one of its `groups`, and Authentik's
admins (`admins = false` to make them need a group too). Someone who is
disabled may not, admins included.

firn knows no app. Each app is reached through an **adapter**: the built-in
SQL adapter with the app's queries in config, or a command of your own. The
adapter runs in the same unit as the policy, so the app's credentials stay
there and firn holds none.

## What a run does

1. **No longer allowed → blocked.** The accounts of people who may no
   longer use the app are blocked, never deleted, and their sessions
   revoked. When they may again, the block is lifted, but only a block this
   module set: one an admin set stays. An app that can't block has its
   sessions revoked instead, if it can, and Authentik's sign-in does the
   rest.
2. **Held names → published.** Every name the app holds is published, and
   someone [joining](authentik.md#joining-and-signing-in) can't take it.
   So a newcomer can't step into the account of someone who left. A name
   is free again once you delete the old account in the app.

Accounts made inside the app (local, service, bot: any account sign-in
doesn't find by an ID or username) are never touched. The journal lists
them when that list changes.

## Where the lists come from

With Authentik on the same host, `firn-member-lists` writes who is in each
group the apps use into [`memberLists.dir`](reference/authentik.md), and
who the admins are into `memberLists.adminsFile`, every minute. A file is
replaced only when it changes, and the apps' units run on that.

- Each line is `<ID> <username>`. The ID is the one apps get as the user's
  ID (OIDC `sub`): the declared `id` for
  [declared people](authentik.md#declared-people), a new one for anyone
  else.
- Someone in a group inside another counts as in both, as in Authentik.
- Disabled people aren't listed.
- A group Authentik doesn't have gets no file, so nobody is blocked for
  it.

So a change made in Authentik's admin interface (someone added to a group,
removed, disabled) reaches the app's accounts within about two minutes.

**Every person has an ID.** Someone made in Authentik's admin interface
gets one when they first sign in to an app, or from `firn-users` within
minutes, whichever comes first. Apps never see another ID for them.

Without Authentik on the host, point `membersDir` (and `adminsFile`) at
files of your own in the same form.

## Careful by default

- **New apps start in `dryRun`**: the journal says what would be blocked
  or unblocked, and nothing changes in the app. A warning at deploy
  reminds you. Read `journalctl -u firn-app-access-<name>` once, then set
  `dryRun = false`. Held names are published either way.
- **Nothing to compare with, nothing changes.** While a group's file isn't
  there, step 1 does nothing.
- **A run that would block more than `maxBlocksPerRun` blocks none** and
  fails. A group that suddenly lost most of its members is more likely a
  mistake.
- **A failed step doesn't stop the others**, and the unit fails at the end
  so you notice. Names are published even when the run failed.

Which blocks are its own is kept in
`/var/lib/firn-app-access/<name>/state.json`; that path follows
[`services.firn.stateDir`](state.md).

## SQL apps

For an app with its accounts in SQLite or Postgres, give the queries:

```nix
services.firn.appAccess.wiki = {
  groups = [ "wiki-users" ];
  adapter.sql = {
    identity = "subject";   # subjects are IDs ("name": usernames)
    database = { type = "sqlite3"; path = "/var/lib/wiki/wiki.db"; };
    queries = {
      # (id, name, subject, blocked), one row per ID sign-in finds it by
      list = "SELECT id, name, oidc_sub, disabled FROM users";
      names = "SELECT name FROM users";
      block = "UPDATE users SET disabled = 1 WHERE id = :id";
      unblock = "UPDATE users SET disabled = 0 WHERE id = :id";
      revoke = "DELETE FROM sessions WHERE user_id = :id";
    };
  };
  serviceConfig = { User = "wiki"; ReadWritePaths = [ "/var/lib/wiki" ]; };
  after = [ "wiki.service" ];
  dryRun = false;  # after reading the journal once
};
```

- **`list`** returns one row per subject the app's sign-in finds the
  account by: an account known by two IDs is two rows. An account with
  none is one row with `NULL` as subject, and is left alone.
- **`block`, `unblock`, `revoke`** are lists of statements, or one string.
  Leave one empty and that op isn't offered. `:id` is bound as a
  parameter, never pasted in.
- **`block` must be reversible and close every way in** that doesn't pass
  through the identity provider: tokens, keys, app passwords. Never a
  delete.
- **Postgres** works the same: `type = "postgres"`, `user` and `name`,
  over the local socket with peer authentication, so the unit's `User` is
  the role and there is no password.

`serviceConfig` is merged into the unit: the user that can reach the
database, `ReadWritePaths` for SQLite, `LoadCredential` for anything
secret. By default the unit runs as the `firn-app-access` system user in a
hardened sandbox.

## Writing an adapter

An adapter is a command set as `adapter.command` (a string, or a list for
its first arguments). It is called as `<command> <op> [args...]` and
answers with one JSON object on stdout:

| Op | Output | |
|---|---|---|
| `describe` | `{"protocol": 1, "identity": "subject"\|"name", "ops": [...]}` | required |
| `list` | `{"accounts": [{"id", "name", "subjects": [...], "blocked"}]}` | required |
| `names` | `{"names": [...]}` | required |
| `block <id>`, `unblock <id>`, `revoke <id>` | `{}` | optional |

- `ops` lists the optional ops it supports.
- `identity` says what `subjects` are: IDs (`subject`, for apps that find
  people by the OIDC `sub`) or usernames (`name`, for apps that find them
  by name, such as those behind forward auth). Usernames are compared
  without regard to case.
- Exit 0 means done, including "already so". Logs go to stderr.

A sketch, for an app with a REST admin API:

```sh
#!/bin/sh
key=$(cat "$CREDENTIALS_DIRECTORY/api-key")   # LoadCredential, below
case "$1" in
  describe) echo '{"protocol": 1, "identity": "name", "ops": ["block", "unblock", "revoke"]}' ;;
  list)     curl -fsS -H "Authorization: Bearer $key" http://127.0.0.1:8000/admin/users \
              | jq '{accounts: [.[] | {id, name, subjects: [.name], blocked: .disabled}]}' ;;
  names)    curl -fsS -H "Authorization: Bearer $key" http://127.0.0.1:8000/admin/users \
              | jq '{names: [.[].name]}' ;;
  block)    curl -fsS -X POST -H "Authorization: Bearer $key" http://127.0.0.1:8000/admin/users/"$2"/disable && echo '{}' ;;
  unblock)  curl -fsS -X POST -H "Authorization: Bearer $key" http://127.0.0.1:8000/admin/users/"$2"/enable && echo '{}' ;;
  revoke)   curl -fsS -X DELETE -H "Authorization: Bearer $key" http://127.0.0.1:8000/admin/users/"$2"/sessions && echo '{}' ;;
  *) exit 1 ;;
esac
```

```nix
services.firn.appAccess.gallery = {
  groups = [ "family" ];
  adapter.command = "${galleryAdapter}";   # pkgs.writeShellScript, with curl and jq on its path
  serviceConfig.LoadCredential = [ "api-key:/run/secrets/gallery-api-key" ];
  after = [ "gallery.service" ];
};
```

Adapters for specific apps don't live in firn; keep them next to the app's
module.

## Without groups

Leave `groups` empty and the unit only publishes held names: enough for an
app whose accounts you never want blocked, but whose names a newcomer
shouldn't take.

## Coming from `services.firn.accounts`

The module was `services.firn.accounts` before. For each app:

- `accessGroup = "x"` is now `groups = [ "x" ]`.
- `membersFile` is now `membersDir`, a directory of group files; with
  Authentik on the host it needs no setting.
- `subjectMap` and the `link` op are gone: IDs no longer change, since
  everyone's ID is kept in Authentik. Remove `queries.link` and `link`
  from an adapter's `ops`.
- Which blocks were firn's is carried over from
  `/var/lib/firn-accounts/<name>` on the first run, so they're still
  lifted when people are back. The unit is now `firn-app-access-<name>`.
