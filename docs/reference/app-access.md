# app-access: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.appAccess`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [app-access](../app-access.md).

| File | Options | Units and commands |
|---|---|---|
| [modules/app-access](#modulesapp-access) | 26 | 3 |

## modules/app-access

[`modules/app-access/default.nix`](../../modules/app-access/default.nix)

Makes `firn-app-access-state-dir.service`, `firn-app-access-wiki.service`, `firn-app-access-wiki.timer`.

### `services.firn.appAccess`

Apps whose own accounts follow who may use them: the accounts of
people outside the app's groups, or disabled, are blocked (never
deleted) and unblocked when they're back, and the names the app holds
can't be taken by someone joining. One unit per app,
firn-app-access-<name>.

- Type: attribute set of (submodule)
- Default: `{ }`

### `<name>.adapter.command`

The adapter: a command (and its first arguments) answering
`<op> [args...]` with one JSON object on stdout. See "Writing
an adapter" in the app access guide.

- Type: null or ((list of string) or string convertible to it)
- Default: `null`
- Example: `[ "${myAdapter}/bin/my-adapter" "--config" "/etc/my-adapter.json" ]`

### `<name>.adapter.sql`

Use the built-in SQL adapter instead of a command.

- Type: null or (submodule)
- Default: `null`

### `<name>.adapter.sql.database.host`

postgres: socket directory (or host).

- Type: string
- Default: `"/run/postgresql"`

### `<name>.adapter.sql.database.name`

postgres: database name.

- Type: null or string
- Default: `null`

### `<name>.adapter.sql.database.path`

sqlite3: the database file. Give the unit write access with `serviceConfig.ReadWritePaths`.

- Type: null or string
- Default: `null`

### `<name>.adapter.sql.database.port`

postgres: port.

- Type: 16 bit unsigned integer; between 0 and 65535 (both inclusive)
- Default: `5432`

### `<name>.adapter.sql.database.psql`

postgres: the psql binary.

- Type: string
- Default: `"${config.services.postgresql.package}/bin/psql"`

### `<name>.adapter.sql.database.type`

Database engine.

- Type: one of "sqlite3", "postgres"

### `<name>.adapter.sql.database.user`

postgres: role, usually the unit's user (peer authentication, no password).

- Type: null or string
- Default: `null`

### `<name>.adapter.sql.identity`

What the subjects in `queries.list` are: IDs (the OIDC `sub`, for
apps that find people by it) or usernames (for apps that find
people by name, such as those behind forward auth).

- Type: one of "subject", "name"

### `<name>.adapter.sql.queries.block`

Statements that block the account `:id`, reversibly, closing every
way in that doesn't pass through the identity provider (tokens,
keys, app passwords). Never a delete. Empty: the app can't block.

- Type: (list of string) or string convertible to it
- Default: `[ ]`

### `<name>.adapter.sql.queries.list`

Rows of (id, name, subject, blocked), one per subject the app's
sign-in finds the account by. An account without any has one
row with subject NULL: it was made inside the app, and is never
blocked.

- Type: string

### `<name>.adapter.sql.queries.names`

Rows of (name): every name someone joining must not take (users, organizations, aliases).

- Type: string

### `<name>.adapter.sql.queries.revoke`

Statements that end `:id`'s sessions and tokens. Run after every block.

- Type: (list of string) or string convertible to it
- Default: `[ ]`

### `<name>.adapter.sql.queries.unblock`

Statements that undo `block` for `:id`.

- Type: (list of string) or string convertible to it
- Default: `[ ]`

### `<name>.admins`

Whether Authentik admins may use the app without being in
`groups`. A disabled admin is blocked like anyone else.

- Type: boolean
- Default: `true`

### `<name>.adminsFile`

File of the admins who may use the app, in the same form as the
group files. null: admins need to be in `groups` like anyone.

- Type: null or string
- Default: ``config.services.firn.authentik.memberLists.adminsFile, when `admins` is set and Authentik runs on this host``

### `<name>.after`

Units the app needs to be up first.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "wiki.service"
  ]
  ```

### `<name>.dryRun`

Log what would be blocked or unblocked, and change nothing in the
app. On by default: read the unit's journal once, then turn it
off. Held names are published either way.

- Type: boolean
- Default: `true`

### `<name>.groups`

Groups whose members may use the app: being in any one of them
is enough. The accounts of anyone else, and of anyone disabled,
are blocked (never deleted), and unblocked when they may use it
again. Each group must be declared. Empty: nobody's account is
checked; the app only publishes the names it holds.

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "git-users"
  ]
  ```

### `<name>.heldNamesFile`

Where the names the app holds are published, for someone joining
to be refused them. Replaced whole, only when it changed. null:
not published.

- Type: null or string
- Default: `"${config.services.firn.authentik.joining.heldNamesDir}/<name>"`

### `<name>.interval`

How often to check, besides whenever a members file changes.

- Type: string
- Default: `"10min"`

### `<name>.maxBlocksPerRun`

Most accounts one run may block. A run that would block more
blocks none and fails: a group that suddenly lost most of its
members is more likely a mistake.

- Type: positive integer, meaning >0
- Default: `5`

### `<name>.membersDir`

Directory with a file per group, one person per line: "<ID>
<username>". Defaults to Authentik's lists on this host. A file
that isn't there yet means nothing to compare with: nobody is
blocked or unblocked until it is.

- Type: null or string
- Default: `config.services.firn.authentik.memberLists.dir, when Authentik runs on this host`

### `<name>.serviceConfig`

Settings for the unit the run and the adapter share: the user
that can reach the app, credentials (`LoadCredential`), writable
paths. Defaults to the firn-app-access system user and a
hardened sandbox.

- Type: attribute set
- Default: `{ }`
- Example: `{ User = "wiki"; Group = "wiki"; }`
