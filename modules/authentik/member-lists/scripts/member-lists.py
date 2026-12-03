# Lists who is in which group, from Authentik's database, for app access
# (services.firn.appAccess) and anything else on this host that acts on
# membership. Run by firn-member-lists.service every minute:
#
#   argv[1]             Authentik's own Python code (for its settings)
#   FIRN_MEMBER_LISTS   the settings, as JSON: groups, dir, adminsFile
#   RUNTIME_DIRECTORY   where to write the lists (the unit's own, private);
#                       a root step publishes them
#
# Each group gets <dir>/<group>, one line per person: "<ID> <username>",
# the ID being the one apps get (the attribute upn). adminsFile lists the
# Authentik admins the same way. Only people who are enabled are listed;
# someone in a group inside another counts as in both, as in Authentik.
#
# Plain SQL on a connection of its own, not Django: this runs every minute,
# and Django takes seconds to start. Every list is written each run, as
# members/<group> and admins; publishing replaces a published file only when
# it changed, so what watches it runs on real changes only. A group
# Authentik doesn't have (yet) gets no file, rather than an empty one:
# "nobody" would block everyone.
import json
import os
import sys

sys.path.insert(0, sys.argv[1])
out = os.environ["RUNTIME_DIRECTORY"]

import psycopg  # noqa: E402

from authentik.lib.config import CONFIG  # noqa: E402

cfg = json.loads(os.environ["FIRN_MEMBER_LISTS"])

# Direct memberships, and the groups above them.
QUERY = """
with direct as (
  select user_id, group_id from authentik_core_user_groups
), member as (
  select user_id, group_id from direct
  union
  select d.user_id, a.ancestor_id from direct d
    join authentik_core_groupancestry a on a.descendant_id = d.group_id
)
select g.name, g.is_superuser, u.username, u.attributes->>'upn'
  from member m
  join authentik_core_group g on g.group_uuid = m.group_id
  join authentik_core_user u on u.id = m.user_id
 where u.is_active
   and (g.name = any(%s) or g.is_superuser)
"""


def connect():
    def get(key):
        value = CONFIG.get(f"postgresql.{key}")
        return value if value not in (None, "") else None

    params = {
        "host": get("host"),
        "port": get("port"),
        "dbname": get("name"),
        "user": get("user"),
        "password": get("password"),
        "sslmode": get("sslmode"),
        "sslrootcert": get("sslrootcert"),
        "sslcert": get("sslcert"),
        "sslkey": get("sslkey"),
        "options": "-c search_path=%s" % (get("default_schema") or "public"),
        "application_name": "firn-member-lists",
    }
    return psycopg.connect(**{k: v for k, v in params.items() if v is not None})


def write(path, people):
    with open(path, "w") as f:
        f.write("".join(f"{i} {name}\n" for i, name in sorted(people)))


with connect() as db:
    rows = db.execute(QUERY, [cfg["groups"]]).fetchall()
    existing = {r[0] for r in db.execute(
        "select name from authentik_core_group where name = any(%s)", [cfg["groups"]])}

lists = {g: set() for g in cfg["groups"] if g in existing}
admins = set()
no_id = set()
for group, superuser, username, upn in rows:
    if not upn:
        no_id.add(username)
        continue
    if group in lists:
        lists[group].add((upn, username))
    if superuser:
        admins.add((upn, username))

os.makedirs(os.path.join(out, "members"), exist_ok=True)
for group in cfg["groups"]:
    if group in lists:
        write(os.path.join(out, "members", group), lists[group])
    elif os.path.exists(os.path.join(cfg["dir"], group)):
        print(f"group {group}: no longer in Authentik; its list stays as it was", flush=True)
    else:
        print(f"group {group}: not in Authentik yet; no list", flush=True)
write(os.path.join(out, "admins"), admins)

# Left out until they have an ID (firn gives one within minutes, and at
# their next sign-in to an app). Said when that changes.
said = os.path.join(os.path.dirname(cfg["adminsFile"]), ".no-id")
try:
    with open(said) as f:
        before = f.read()
except FileNotFoundError:
    before = ""
now = "".join(f"{n}\n" for n in sorted(no_id))
with open(os.path.join(out, ".no-id"), "w") as f:
    f.write(now)
if now != before and no_id:
    print(f"left out until they have an ID: {', '.join(sorted(no_id))}", flush=True)
