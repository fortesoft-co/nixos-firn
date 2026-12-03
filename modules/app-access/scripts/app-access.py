"""Keep one app's accounts in line with who may use it.

Run by firn-app-access-<app>.service, as the app's unit user:
  argv[1]   JSON config (non-secret): see default.nix

Who may use the app: anyone in one of its groups (the files
<membersDir>/<group>), and Authentik admins when adminsFile is set. Each file
has one line per person, "<ID> <username>"; people who are disabled are left
out of them, so they count as outside.

The app is reached only through its adapter, a command answering
`<adapter> <op> [args...]` with one JSON object on stdout (logs on stderr,
exit 0 = done, including "already so"). Ops: describe, list, names, and
optionally block, unblock, revoke. This script holds the policy; the
adapter only does what it's told.

A run, in order:
  1. block / lift: an account none of whose subjects is someone allowed is
     blocked (and its sessions revoked); one blocked by this script whose
     owner is allowed again is unblocked. Blocks an admin set are left
     alone. Accounts without subjects (made inside the app: local, service,
     bot) are never touched, only reported when that list changes.
  2. names: every name the app holds is written, for joining to refuse.

Guards: a members file that isn't there means nothing to compare with, so
step 1 changes nothing. More blocks than maxBlocksPerRun applies none of
them. A failed step doesn't stop the later ones; the run exits non-zero at
the end. dryRun logs what step 1 would do and changes nothing in the app
(names are still published: they only make joining refuse more).
"""

import json
import os
import subprocess
import sys

PROTOCOL = 1
OPTIONAL_OPS = {"block", "unblock", "revoke"}

sys.stdout.reconfigure(line_buffering=True)

cfg = json.load(open(sys.argv[1]))
app = cfg["name"]
dry = cfg["dryRun"]
failures = []


def log(msg):
    print("%s: %s" % (app, msg))


class AdapterError(Exception):
    pass


def call(op, *args):
    argv = cfg["adapter"] + [op] + list(args)
    r = subprocess.run(argv, stdout=subprocess.PIPE, text=True)
    if r.returncode != 0:
        raise AdapterError("adapter %s failed (exit %d)" % (op, r.returncode))
    try:
        out = json.loads(r.stdout)
    except ValueError:
        raise AdapterError("adapter %s: output is not JSON" % op)
    if not isinstance(out, dict):
        raise AdapterError("adapter %s: output is not a JSON object" % op)
    return out


def read_people(path):
    """(ID, username) per line; the username is the rest of the line."""
    with open(path) as f:
        rows = [line.split(None, 1) for line in f if line.strip()]
    return [(r[0], r[1].strip() if len(r) > 1 else "") for r in rows]


def describe():
    d = call("describe")
    if d.get("protocol") != PROTOCOL:
        raise AdapterError("adapter speaks protocol %r, this core speaks %d"
                           % (d.get("protocol"), PROTOCOL))
    if d.get("identity") not in ("subject", "name"):
        raise AdapterError("adapter identity %r: expected subject or name" % d.get("identity"))
    ops = set(d.get("ops", []))
    unknown = ops - OPTIONAL_OPS
    if unknown:
        raise AdapterError("adapter offers unknown ops: %s" % ", ".join(sorted(unknown)))
    return d["identity"], ops


def list_accounts():
    accounts = call("list").get("accounts")
    if not isinstance(accounts, list):
        raise AdapterError("adapter list: no accounts array")
    out = {}
    for a in accounts:
        try:
            aid, name = str(a["id"]), str(a["name"])
            subjects = {str(s) for s in a.get("subjects") or []}
            blocked = bool(a.get("blocked", False))
        except (KeyError, TypeError):
            raise AdapterError("adapter list: malformed account %r" % (a,))
        if aid in out:
            raise AdapterError("adapter list: account %s listed twice" % aid)
        out[aid] = {"name": name, "subjects": subjects, "blocked": blocked}
    return out


def load_state():
    try:
        with open(cfg["stateFile"]) as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def save_state(state):
    tmp = cfg["stateFile"] + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
    os.replace(tmp, cfg["stateFile"])


def allowed_people():
    """Everyone who may use the app, or None while a list isn't there."""
    files = [os.path.join(cfg["membersDir"], g) for g in cfg["groups"]]
    if cfg["adminsFile"] is not None:
        files.append(cfg["adminsFile"])
    rows = []
    for path in files:
        try:
            rows += read_people(path)
        except FileNotFoundError:
            log("%s: not there yet; nothing to compare with" % path)
            return None
    return rows


def lifecycle(state):
    try:
        identity, ops = describe()
    except AdapterError as e:
        failures.append(str(e))
        return

    if not cfg["groups"]:
        return
    rows = allowed_people()
    if rows is None:
        return
    if identity == "subject":
        allowed = {i for i, _ in rows}
    else:
        allowed = {n.lower() for _, n in rows if n}

    try:
        accounts = list_accounts()
    except AdapterError as e:
        failures.append(str(e))
        return

    # Made inside the app, not through sign-in: never blocked, reported
    # when the list changes.
    local = sorted(a["name"] for a in accounts.values() if not a["subjects"])
    if local != state.get("local"):
        if local:
            log("accounts made inside the app, left alone: %s" % ", ".join(local))
        state["local"] = local

    ours = set(state.get("blocked", []))
    can_block = "block" in ops
    if not can_block:
        log("the app can't block accounts; relying on the identity provider"
            + (" and revoking sessions" if "revoke" in ops else ""))

    to_block, to_lift = [], []
    for aid, a in sorted(accounts.items()):
        if not a["subjects"]:
            continue
        if identity == "subject":
            known = a["subjects"]
        else:
            known = {s.lower() for s in a["subjects"]}
        inside = bool(known & allowed)
        # Without a block op, "blocked" means "handled by us already".
        blocked = a["blocked"] if can_block else aid in ours
        if not inside and not blocked:
            to_block.append(aid)
        elif inside and blocked and aid in ours:
            to_lift.append(aid)
        elif inside and not blocked:
            # Allowed again, or lifted by hand: no longer ours to lift.
            ours.discard(aid)

    names = lambda ids: ", ".join(accounts[a]["name"] for a in ids)

    if len(to_block) > cfg["maxBlocksPerRun"]:
        failures.append(
            "%d accounts lost access, more than the limit of %d per run; blocking none: %s"
            % (len(to_block), cfg["maxBlocksPerRun"], names(to_block)))
        log(failures[-1])
        to_block = []

    if dry:
        for aid in to_block:
            log("%s: no longer allowed; would block (dry run)" % accounts[aid]["name"])
        for aid in to_lift:
            log("%s: allowed again; would unblock (dry run)" % accounts[aid]["name"])
        log("dry run: nothing changed")
        return

    blocked_n = lifted_n = 0
    for aid in to_block:
        n = accounts[aid]["name"]
        try:
            if can_block:
                call("block", aid)
            if "revoke" in ops:
                call("revoke", aid)
        except AdapterError as e:
            failures.append("block %s: %s" % (n, e))
            continue
        ours.add(aid)
        blocked_n += 1
        log("%s: no longer allowed; %s" % (n, "sign-in blocked" if can_block
                                           else "sessions revoked" if "revoke" in ops
                                           else "can't block it here"))
    for aid in to_lift:
        n = accounts[aid]["name"]
        if can_block:
            if "unblock" not in ops:
                log("%s: allowed again, but the app can't unblock; lift it by hand" % n)
                continue
            try:
                call("unblock", aid)
            except AdapterError as e:
                failures.append("unblock %s: %s" % (n, e))
                continue
        ours.discard(aid)
        lifted_n += 1
        log("%s: allowed again; sign-in allowed" % n)

    state["blocked"] = sorted(ours & set(accounts))
    log("%d blocked, %d allowed again" % (blocked_n, lifted_n))


def publish_names():
    if cfg["namesOut"] is None:
        return
    try:
        held = call("names").get("names")
        if not isinstance(held, list):
            raise AdapterError("adapter names: no names array")
    except AdapterError as e:
        failures.append(str(e))
        return
    held = sorted({str(n).strip().lower() for n in held if str(n).strip()})
    if any(len(n.split()) != 1 for n in held):
        failures.append("adapter names: a name with whitespace in it")
        return
    tmp = cfg["namesOut"] + ".tmp"
    with open(tmp, "w") as f:
        f.write("".join(n + "\n" for n in held))
    os.replace(tmp, cfg["namesOut"])
    log("%d names held" % len(held))


state = load_state()
before = json.dumps(state, sort_keys=True)
lifecycle(state)
# A dry run keeps no record of blocks (it made none), only of what it reported.
if json.dumps(state, sort_keys=True) != before:
    save_state(state)
publish_names()

if failures:
    for f in failures:
        print("%s: failed: %s" % (app, f), file=sys.stderr)
    sys.exit(1)
