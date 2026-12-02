# state: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [state](../state.md).

| File | Options | Units and commands |
|---|---|---|
| [state-option](#state-option) | 1 | 0 |

## state-option

[`lib/state-option.nix`](../../lib/state-option.nix)

### `stateDir`

Where nixos-firn keeps persistent state: authentik/, lldap/ and
accounts/ under it, so a reinstalled host with the same config and
this path finds everything again. Each is bind-mounted at the
service's usual /var/lib path. When first set, data already in the
old place is copied over once (the original stays, for you to
delete). The parent must be mounted by the host. null = the usual
/var/lib paths.

- Type: null or string
- Default: `null`
- Example: `"/srv/firn"`
