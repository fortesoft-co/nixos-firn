# Keeping state

Option `services.firn.stateDir`, in every module

```nix
services.firn.stateDir = "/srv/firn";   # e.g. on a backed-up drive
```

Everything the stack has to remember then lives under one path:

| Folder | What | Mounted at |
|---|---|---|
| `authentik/` | [Authentik](authentik.md)'s media and certificates | `/var/lib/authentik` |
| `app-access/` | which blocks are [app access](app-access.md)' own | `/var/lib/firn-app-access` |

Each is bind-mounted at the service's usual path, so nothing else in the
config changes.

Not included: Authentik's database is in Postgres
(`services.postgresql.dataDir`), and certificates are reissued on their own.
Move or back up Postgres separately. The database holds everyone who isn't
declared in config, with their IDs, passwords and second factors; a host
rebuilt without it still has the declared people, with the same IDs, so no
app sees strangers, but they set their password again.

`authentik.stateDir` overrides its folder.

## Turning it on for a running host

One switch. For each folder, the first time it is missing or empty:

- the old data is copied in (from `/var/lib/<name>`, or the DynamicUser
  copy in `/var/lib/private/<name>`), into a temporary folder first and
  then moved into place, so an interrupted copy is never mistaken for a
  finished one;
- the original stays where it was, for you to delete once you're happy;
- later starts copy nothing.

Authentik then runs as a static system user instead of DynamicUser, since a DynamicUser's state can't sit on a bind mount.

The switch mounts the new folders. A folder whose mount changed (moving
`stateDir`, or Authentik's from a path you set before) needs a reboot to
switch over; until then the old mount keeps working.

**Moving data that's already outside `/var/lib`.** The copy only reads the
usual paths. If, say, Authentik's files already lived on the drive under
another name, move them into the new folder yourself before switching:

```sh
mkdir -p /srv/firn
mv /srv/authentik /srv/firn/authentik   # same filesystem: a rename
```

## Requirements

- The parent of `stateDir` is mounted by the host (in `fileSystems`); each
  folder's setup waits for it.
- `authentik/` is owned by Authentik's user, fixed on
  every boot; in `app-access/`, each app's unit owns its own folder.
- Without a `stateDir` nothing changes: services use `/var/lib` as before.

## Backups

Stop the services that write while you copy: `authentik.service`,
`authentik-worker.service`, and Postgres for Authentik's database (or dump
it with `pg_dump` while it runs). Restoring is the reverse: put the folders
back under `stateDir` before the first boot.

| Option | Default | |
|---|---|---|
| `services.firn.stateDir` | `null` | Where the stack keeps its state; `null` = the usual `/var/lib` paths. |
