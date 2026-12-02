# accounts: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.accounts`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [accounts](../accounts.md).

| File | Options | Units and commands |
|---|---|---|
| [modules/accounts](#modulesaccounts) | 0 | 3 |
| [options](#options) | 26 | 0 |

## modules/accounts

[`modules/accounts/default.nix`](../../modules/accounts/default.nix)

Makes `firn-accounts-state-dir.service`, `firn-accounts-wiki.service`, `firn-accounts-wiki.timer`.

## options

[`modules/accounts/options.nix`](../../modules/accounts/options.nix)

### `services.firn.accounts`

Apps whose own accounts follow the directory: accounts of people who
left the access group are blocked, accounts known by an old ID are
linked to the new one, and the names the app holds are kept from
sign-up. One unit per app, firn-accounts-<name>.

- Type: attribute set of (submodule)
- Default: `{ }`

### `<name>.accessGroup`

Directory group whose members may use the app. Accounts of
anyone else are blocked (never deleted), and unblocked when they
are back. null = only publish held names.

- Type: null or string
- Default: `null`
- Example: `"git-users"`

### `<name>.adapter.command`

The adapter: a command (and its first arguments) answering
`<op> [args...]` with one JSON object on stdout; see the
"App accounts" section of the README.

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

sqlite3: the database file. Give the unit write access with serviceConfig.ReadWritePaths.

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

What the subjects in `queries.list` are: directory IDs (the OIDC
sub, for apps that find people by it) or usernames (for apps that
find people by name).

- Type: one of "subject", "name"

### `<name>.adapter.sql.queries.block`

Statements that block the account :id, reversibly, closing every
way in that doesn't pass through the identity provider (tokens,
keys, app passwords). Never a delete. Empty = the app can't block.

- Type: (list of string) or string convertible to it
- Default: `[ ]`

### `<name>.adapter.sql.queries.link`

Statements that make account :id answer to :subject as well (ID migrations).

- Type: (list of string) or string convertible to it
- Default: `[ ]`

### `<name>.adapter.sql.queries.list`

Rows of (id, name, subject, blocked), one per subject the app's
sign-in finds the account by; an account without any has one
row with subject NULL (it is then never blocked or linked).

- Type: string

### `<name>.adapter.sql.queries.names`

Rows of (name): every name a newcomer must not take (users, organizations, aliases).

- Type: string

### `<name>.adapter.sql.queries.revoke`

Statements that end :id's sessions and tokens. Run after every block.

- Type: (list of string) or string convertible to it
- Default: `[ ]`

### `<name>.adapter.sql.queries.unblock`

Statements that undo `block` for :id.

- Type: (list of string) or string convertible to it
- Default: `[ ]`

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

Log what would be blocked, unblocked or linked, and change
nothing in the app. On by default: read the unit's journal once,
then turn it off. Held names are published either way.

- Type: boolean
- Default: `true`

### `<name>.heldNamesFile`

Where the names the app holds are published, for enrollment to
refuse. Replaced whole, only when it changed. null = don't
publish.

- Type: null or string
- Default: `"${config.services.firn.directory.enrollment.heldNamesDir}/<name>"`

### `<name>.interval`

How often to check, besides whenever membersFile or subjectMap changes.

- Type: string
- Default: `"10min"`

### `<name>.maxBlocksPerRun`

Most accounts one run may block. A run that would block more
blocks none and fails: a group that suddenly lost most of its
members is more likely a mistake.

- Type: positive integer, meaning >0
- Default: `5`

### `<name>.membersFile`

File of "<directory ID> <username>" lines, one per member of
accessGroup. Defaults to the directory's file on this host.

- Type: null or string
- Default: `"${config.services.firn.directory.groupMembers}/${accessGroup}"`

### `<name>.serviceConfig`

Settings for the unit the run and the adapter share: the user
that can reach the app, credentials (LoadCredential), writable
paths. Defaults to the firn-accounts system user and a hardened sandbox.

- Type: attribute set
- Default: `{ }`
- Example: `{ User = "wiki"; Group = "wiki"; }`

### `<name>.subjectMap`

File of "<old ID> <new ID>" lines. An account known by an old ID
counts as the new one and, when the adapter can link, is linked
to it. While the file isn't there (Authentik not sending
directory IDs yet), nobody is blocked or unblocked. null = IDs
never change.

- Type: null or string
- Default: `config.services.firn.authentik.directorySource.subjectMap, when Authentik syncs a directory on this host`
