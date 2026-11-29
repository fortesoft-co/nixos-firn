"""Keep lldap's built-in admin, whatever other admins do to it.

Run as the lldap user around lldap's start:
  admin-keep.py restore DB IDENTITY USERNAME    before (the database is ours)
  admin-keep.py record  DB IDENTITY USERNAME    after

lldap resets its admin's password on every start, and refuses to start when
that account is gone while another admin exists: the whole directory would
be down. So before each start the account is put back if it was deleted, and
into lldap_admin if it was taken out. lldap then sets its password.

A deleted account also loses its ID, which apps know it by. `record` notes
the ID on the first start; `restore` puts it back, also on an account that
was deleted and created again by hand under the same name.
"""

import datetime
import json
import os
import sqlite3
import sys
import time
import uuid

ADMIN_GROUP = "lldap_admin"
mode, db_path, identity_path, username = sys.argv[1:5]


def identities():
    try:
        with open(identity_path) as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def has_tables(db):
    names = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
    return {"users", "groups", "memberships"} <= names


def admin_group(db):
    row = db.execute("SELECT group_id FROM groups WHERE display_name = ?", (ADMIN_GROUP,)).fetchone()
    return row and row[0]


def find(db):
    return db.execute("SELECT uuid, creation_date FROM users WHERE user_id = ?", (username,)).fetchone()


def fresh_identity():
    # As lldap makes them (Uuid::from_name_and_date).
    now = datetime.datetime.now(datetime.timezone.utc)
    return {
        "uuid": str(uuid.uuid3(uuid.NAMESPACE_X500, username + now.isoformat())),
        "creation_date": now.strftime("%Y-%m-%d %H:%M:%S.%f"),
    }


def restore():
    if not os.path.exists(db_path):
        return  # first start: lldap creates everything
    db = sqlite3.connect(db_path, timeout=30)
    db.execute("PRAGMA foreign_keys = ON")
    if not has_tables(db):
        return
    group = admin_group(db)
    if group is None:
        return  # lldap recreates its groups and, with no admins, the admin
    known = identities().get(username)
    with db:
        row = find(db)
        if row is None:
            # A name that was never here (adminUsername changed) gets an ID.
            identity = known or fresh_identity()
            # An address nobody can hold; provisioning sets the declared one.
            email = "%s-%s@restored.invalid" % (username, identity["uuid"])
            now = fresh_identity()["creation_date"]
            values = {
                "user_id": username,
                "email": email,
                "lowercase_email": email.lower(),
                "display_name": "Administrator",
                "creation_date": identity["creation_date"],
                "uuid": identity["uuid"],
                "modified_date": now,
                "password_modified_date": now,
            }
            columns = {r[1] for r in db.execute("PRAGMA table_info(users)")}
            values = {k: v for k, v in values.items() if k in columns}
            db.execute(
                "INSERT INTO users (%s) VALUES (%s)" % (", ".join(values), ", ".join("?" * len(values))),
                tuple(values.values()),
            )
            print("admin account %s was missing; put back%s" % (username, " with its ID" if known else ""))
        elif known and row[0] != known["uuid"]:
            db.execute(
                "UPDATE users SET uuid = ?, creation_date = ? WHERE user_id = ?",
                (known["uuid"], known["creation_date"], username),
            )
            print("admin account %s was deleted and recreated; its ID is back" % username)
        member = db.execute(
            "SELECT 1 FROM memberships WHERE user_id = ? AND group_id = ?", (username, group)
        ).fetchone()
        if not member:
            db.execute("INSERT INTO memberships (user_id, group_id) VALUES (?, ?)", (username, group))
            print("admin account %s was not in %s; added back" % (username, ADMIN_GROUP))
    db.close()


def record():
    known = identities()
    if username in known:
        return
    # First start: wait for lldap to create the account.
    for _ in range(60):
        if os.path.exists(db_path):
            db = sqlite3.connect("file:%s?mode=ro" % db_path, uri=True, timeout=30)
            try:
                row = find(db) if has_tables(db) else None
            finally:
                db.close()
            if row:
                known[username] = {"uuid": row[0], "creation_date": row[1]}
                tmp = identity_path + ".new"
                with open(tmp, "w") as f:
                    json.dump(known, f)
                    f.flush()
                    os.fsync(f.fileno())
                os.replace(tmp, identity_path)
                print("admin account %s: ID recorded" % username)
                return
        time.sleep(1)
    sys.exit("admin account %s did not appear in %s" % (username, db_path))


{"restore": restore, "record": record}[mode]()
