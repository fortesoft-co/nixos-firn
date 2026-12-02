# Module layout

One folder per module. Inside it, one topic per file:

- **A topic is named after its option**, where it has one: `oidc/` holds
  `oidcClients`, `directory-source/` holds `directorySource`. A topic with
  no options is named after what it does: `gate-groups/`, `delete-guard/`.
- **Options sit next to the code that uses them**, in the same file.
- **A topic that runs programs is a folder**: `default.nix`, and the programs
  in `scripts/`, named after the unit or command that runs them. A topic
  without programs is a single `.nix` file.
- **Code in another language goes in its own file** once it's more than about
  15 lines, unless it's mostly Nix values (blueprints, nginx snippets).
- **Shared helpers** go in the module's `lib.nix`, which is not a module:
  topics import it.

Modules written before these rules (accounts, alerts, directory) follow them
when they're next reworked.

Each option's description is published as is in `docs/reference/`, which
`nix run .#update-reference` writes from the modules (the docs check fails
while it's out of date). Write descriptions for the person running a server:
what the option does and what happens when it's set.
