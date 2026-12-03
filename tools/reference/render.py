"""Write docs/reference/<page>.md from the JSON default.nix gathers.

argv[1]  the JSON: options, units, commands
argv[2]  the directory to write the pages into
"""

import json
import os
import re
import sys

data = json.load(open(sys.argv[1]))
out = sys.argv[2]

# The page an option belongs on: its module's, or state/tunnel for the two
# options every module shares, and app-access for appAccess (its folder's
# name).
SPECIAL = {"stateDir": "state", "tunnelConfig": "tunnel", "appAccess": "app-access"}
# The options a page covers.
PREFIX = {
    "state": "services.firn",
    "tunnel": "services.firn.tunnelConfig",
    "app-access": "services.firn.appAccess",
}
# Where a module's files live, for pages named differently.
MODULE_DIR = {"state": "lib", "tunnel": "modules/tunnel"}


def page_of_option(name):
    return SPECIAL.get(name.split(".")[2], name.split(".")[2])


def page_of_file(path):
    parts = path.split("/")
    if parts[0] == "modules":
        return parts[1]
    if path == "lib/state-option.nix" or path == "lib/state.nix":
        return "state"
    return None


def topic(path, page):
    """The file's name within its module: users, server, ..."""
    base = MODULE_DIR.get(page, "modules/" + page)
    t = path[len(base) + 1 :] if path.startswith(base + "/") else path
    t = re.sub(r"(/default)?\.nix$", "", t)
    return t or "default"


def file_link(path):
    shown = path if path.endswith(".nix") else path + "/default.nix"
    return "[`%s`](../../%s)" % (shown, shown)


def short(name, page):
    prefix = PREFIX.get(page, "services.firn." + page) + "."
    return name[len(prefix) :] if name.startswith(prefix) else name


def value(text):
    if text is None:
        return None
    text = text.strip()
    if "\n" in text:
        return "\n\n  ```nix\n" + "\n".join("  " + line for line in text.split("\n")) + "\n  ```"
    return " `%s`" % text if "`" not in text else " ``%s``" % text


def description(text):
    lines = (text or "").strip("\n").split("\n")
    indent = min((len(l) - len(l.lstrip()) for l in lines if l.strip()), default=0)
    return "\n".join(l[indent:] for l in lines).strip()


pages = {}


def section(page, path):
    p = pages.setdefault(page, {})
    return p.setdefault(path, {"options": [], "units": [], "commands": []})


for o in data["options"]:
    page = page_of_option(o["name"])
    path = o["declarations"][0] if o["declarations"] else "unknown"
    section(page, path)["options"].append(o)

for kind in ("units", "commands"):
    for item in data[kind]:
        for path in item["files"]:
            page = page_of_file(path)
            if page is not None and page in pages:
                section(page, path)[kind].append(item)

UNIT_SUFFIX = {"services": "service", "timers": "timer", "sockets": "socket", "paths": "path"}

for page, sections in sorted(pages.items()):
    prefix = PREFIX.get(page, "services.firn." + page)
    w = [
        "# %s: options reference" % page,
        "",
        "<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->",
        "",
        "Every option under `%s`, grouped by the file that declares it, with the"
        " systemd units and commands each file makes. How to use them:"
        " [%s](../%s.md)." % (prefix, page, page),
        "",
    ]
    order = sorted(sections, key=lambda p: (topic(p, page) != "default", topic(p, page)))
    w += ["| File | Options | Units and commands |", "|---|---|---|"]
    for path in order:
        s = sections[path]
        w.append(
            "| [%s](#%s) | %d | %d |"
            % (topic(path, page), re.sub(r"[^\w\- ]", "", topic(path, page)).replace(" ", "-"), len(s["options"]), len(s["units"]) + len(s["commands"]))
        )
    w.append("")
    for path in order:
        s = sections[path]
        w += ["## %s" % topic(path, page), "", file_link(path), ""]
        things = sorted("`%s.%s`" % (u["name"], UNIT_SUFFIX[u["kind"]]) for u in s["units"])
        things += sorted("`%s` (command)" % c["name"] for c in s["commands"])
        if things:
            w += ["Makes " + ", ".join(things) + ".", ""]
        for o in sorted(s["options"], key=lambda o: o["name"]):
            w += ["### `%s`" % short(o["name"], page), ""]
            d = description(o["description"])
            if d:
                w += [d, ""]
            w.append("- Type: %s" % o["type"])
            if o["readOnly"]:
                w.append("- Read-only")
            if o["default"] is not None:
                w.append("- Default:" + value(o["default"]))
            if o["example"] is not None:
                w.append("- Example:" + value(o["example"]))
            w.append("")
    with open(os.path.join(out, page + ".md"), "w") as f:
        f.write("\n".join(w).rstrip("\n") + "\n")
