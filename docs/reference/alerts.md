# alerts: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.alerts`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [alerts](../alerts.md).

| File | Options | Units and commands |
|---|---|---|
| [modules/alerts](#modulesalerts) | 0 | 2 |
| [options](#options) | 7 | 0 |

## modules/alerts

[`modules/alerts/default.nix`](../../modules/alerts/default.nix)

Makes `firn-alert-failed@.service`, `firn-alert-ok@.service`.

## options

[`modules/alerts/options.nix`](../../modules/alerts/options.nix)

### `command`

A command (and its first arguments) that gets each alert as one
JSON object on stdin: event ("failed" or "recovered"), host, unit,
result, since, at, and lines (the failed run's last journal lines).
Runs alongside urlsFile when both are set; give it credentials
with serviceConfig.LoadCredential.

- Type: null or ((list of string) or string convertible to it)
- Default: `null`
- Example: `[ "${myNotifier}/bin/notify" ]`

### `enable`

Whether to enable alerts when a unit fails: one message when it starts failing, none
while it keeps failing, and one when it succeeds again.

- Type: boolean
- Default: `false`
- Example: `true`

### `journalLines`

How many of the failed run's last journal lines an alert carries.

- Type: integer between 0 and 200 (both inclusive)
- Default: `20`

### `scope`

Which units to watch. "firn": the stack's own units on this host
(directory, Authentik, app accounts, certificates, nginx, dnsmasq,
the tunnel, state setup) plus `units`. "all": every service on the
host, the ones you write included.

- Type: one of "firn", "all"
- Default: `"firn"`

### `serviceConfig`

Settings merged into the alert units, e.g. credentials for `command`.

- Type: attribute set
- Default: `{ }`
- Example: `{ LoadCredential = [ "token:/run/secrets/notify-token" ]; }`

### `units`

More units to watch with scope = "firn".

- Type: list of string
- Default: `[ ]`
- Example:

  ```nix
  [
    "restic-backups-daily.service"
    "wiki.service"
  ]
  ```

### `urlsFile`

Runtime path to a root-only file of Apprise URLs, one per line
(e.g. `ntfys://token@ntfy.example.com/gateway`,
`mailtos://user:password@mail.example.com`): every alert goes to
each. URLs often carry a token, so the file reaches only the alert
unit, as a systemd credential. See Apprise's documentation for the
services and their URL forms.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`
- Example: `"/run/secrets/alert-urls"`
