# Applies services.firn.authentik.users and .groups to Authentik. Run inside
# `manage.py shell` by firn-users.service, on every deploy and on a timer:
#
#   FIRN_USERS               path of the JSON config (nothing secret in it)
#   $CREDENTIALS_DIRECTORY   user-<name>: initial password of <name>
#                            password-<name>: password of built-in <name>
#
# Which people and groups are firn's is recorded in the schema "firn" of
# Authentik's own database, so one backup holds both. No foreign keys: they
# would get in the way of Authentik's migrations and of deletions.
#
# A problem with one person never stops the others. Problems are listed at
# the end and fail the unit. Notes (rights given in Authentik rather than by
# config) are printed once, when first found, and don't.
import datetime
import json
import os
import time
import uuid

from django.contrib.contenttypes.models import ContentType
from django.db import connection, transaction
from django.db.models import Q

from authentik.core.models import (
    MANAGED_ROLE_PREFIX_GROUP,
    MANAGED_ROLE_PREFIX_USER,
    USER_ATTRIBUTE_CHANGE_EMAIL,
    USER_ATTRIBUTE_CHANGE_NAME,
    USER_ATTRIBUTE_CHANGE_USERNAME,
    Group,
    User,
    UserTypes,
)

try:
    from authentik.core.models import ObjectAttribute
except ImportError:  # before Authentik 2026.8
    ObjectAttribute = None

ID = "upn"  # what OIDC clients send as the user's ID (sub_mode user_upn)
# POSIX numbers, read by the LDAP outpost (as strings; it ignores others).
# A person's own group is their uidNumber.
UID, GID = "uidNumber", "gidNumber"
FIRST_GIVEN, LAST = 30000, 59999  # config pins from 20000; firn gives these
MARKER = "nixos-firn-managed"
FLAGS = (USER_ATTRIBUTE_CHANGE_USERNAME, USER_ATTRIBUTE_CHANGE_NAME, USER_ATTRIBUTE_CHANGE_EMAIL)
PEOPLE = (UserTypes.INTERNAL, UserTypes.EXTERNAL)

with open(os.environ["FIRN_USERS"]) as f:
    cfg = json.load(f)
wanted = cfg["users"]
wanted_groups = cfg["groups"]
reserved = {name.lower() for name in cfg["reserved"]}
prefixes = tuple(cfg["reservedPrefixes"])
by_id = {u["id"]: name for name, u in wanted.items()}
problems = []


def say(text):
    print(text, flush=True)


def problem(text):
    if text not in problems:
        problems.append(text)


def sql(query, *args):
    with connection.cursor() as c:
        c.execute(query, args)
        return c.fetchall() if c.description else None


class Person:
    """A row of firn.person: someone config declares, or declared before."""

    def __init__(self, id, user_uuid, username, state, active):
        # active: not locked by an admin. While removed, as it was before.
        self.id, self.uuid, self.username, self.state, self.active = id, user_uuid, username, state, active

    def save(self):
        sql(
            "insert into firn.person (id, user_uuid, username, state, active) values (%s, %s, %s, %s, %s)"
            " on conflict (id) do update set user_uuid = excluded.user_uuid, username = excluded.username,"
            " state = excluded.state, active = excluded.active",
            self.id, str(self.uuid), self.username, self.state, self.active,
        )

    def delete(self):
        sql("delete from firn.person where id = %s", self.id)


def tables():
    if sql(
        "select to_regclass('firn.person') is not null and to_regclass('firn.declared_group') is not null"
        " and to_regclass('firn.notice') is not null and to_regclass('firn.number') is not null"
        " and to_regprocedure('firn.give_number(text)') is not null"
    )[0][0]:
        return True
    if not wanted and not wanted_groups and not reserved:
        return False
    sql("create schema if not exists firn")
    sql(
        "create table if not exists firn.person (id text primary key, user_uuid uuid not null unique,"
        " username text not null, state text not null check (state in ('managed', 'removed')),"
        " active boolean not null)"
    )
    sql(
        "create table if not exists firn.declared_group (name text primary key,"
        " group_uuid uuid not null unique, admin boolean not null)"
    )
    # Notes already printed, so each is printed once.
    sql("create table if not exists firn.notice (text text primary key)")
    # Every uid/gid number ever given or pinned, and to whom, so none is
    # given twice: files may still carry it. owner: user:<pk> or
    # group:<pk> for numbers firn gave, person:<id> or declared-group:<name>
    # for numbers config pins.
    sql("create table if not exists firn.number (number integer primary key, owner text not null)")
    # Also called by the join flow, so someone joining has a number at once.
    sql(
        "create or replace function firn.give_number(owner text) returns integer language plpgsql as $$"
        " declare n integer;"
        " begin"
        "   perform pg_advisory_xact_lock(hashtext('firn.number'));"
        f"   select greatest(coalesce(max(number), 0), {FIRST_GIVEN - 1}) + 1 into n from firn.number;"
        f"   if n > {LAST} then raise exception 'no uid/gid numbers left (all of {FIRST_GIVEN}-{LAST} given)'; end if;"
        "   insert into firn.number (number, owner) values (n, owner);"
        "   return n;"
        " end $$"
    )
    return True


# ── uid and gid numbers ─────────────────────────────────────────────────────


def number_owner(owner):
    """Who a recorded owner is, for messages."""
    kind, _, key = owner.partition(":")
    if kind == "person":
        user = User.objects.filter(**{f"attributes__{ID}": key}).first()
        return f"declared person {user.username if user else key}"
    if kind == "declared-group":
        return f"declared group {key}"
    if kind == "user":
        user = User.objects.filter(pk=key).first()
        return user.username if user else "an account since deleted"
    group = Group.objects.filter(pk=key).first()
    return f"group {group.name}" if group else "a group since deleted"


def claim(number, owner, was=None):
    """Record that config pins `number` for `owner`. `was`: the owner it may
    have been given to before being declared (the account taken over).
    Returns why it can't be, or None."""
    rows = sql("select owner from firn.number where number = %s", number)
    if not rows:
        if number >= FIRST_GIVEN:
            return f"{number} is in {FIRST_GIVEN}-{LAST}, which firn gives out; pick one from 20000-{FIRST_GIVEN - 1}"
        sql("insert into firn.number (number, owner) values (%s, %s)", number, owner)
        return None
    if rows[0][0] == owner:
        return None
    if was is not None and rows[0][0] == was:
        sql("update firn.number set owner = %s where number = %s", owner, number)
        return None
    return f"{number} was given to {number_owner(rows[0][0])}; numbers are never given twice, files may still carry it"


def holders(key, number, exclude=None):
    """Accounts and groups that have `number`: a person's uidNumber is also
    their own group's number, so both count."""
    out = [u.username for u in User.objects.filter(**{f"attributes__{UID}": str(number)}) if u != exclude]
    out += [f"group {g.name}" for g in Group.objects.filter(**{f"attributes__{GID}": str(number)}) if g != exclude]
    return out


def give_numbers():
    """Everyone and every group without a number gets the next one, or the
    one they had. Numbers set some other way are kept, as strings. Declared ones have theirs from
    config (or a problem saying why not)."""
    declared = {
        User: {str(p.uuid) for p in people_rows().values() if p.state == "managed"},
        Group: {str(r[0]) for r in sql("select group_uuid from firn.declared_group")},
    }
    # People and service accounts; not Authentik's own internal ones
    # (outposts'), which never own files.
    numbered = {
        User: User.objects.filter(type__in=(*PEOPLE, UserTypes.SERVICE_ACCOUNT)),
        Group: Group.objects.all(),
    }
    for model, key, kind in ((User, UID, "user"), (Group, GID, "group")):
        for obj in numbered[model]:
            if str(obj.uuid if model is User else obj.pk) in declared[model]:
                continue
            label = obj.username if model is User else f"group {obj.name}"
            value = obj.attributes.get(key)
            if value is None:
                # Gone, not new, when one is recorded: Authentik's blueprints
                # for its own groups set all their attributes, each time
                # they apply. The same number again, files carry it.
                owner = f"{kind}:{obj.pk}"
                had = sql("select min(number) from firn.number where owner = %s", owner)[0][0]
                number = had if had is not None else sql("select firn.give_number(%s)", owner)[0][0]
                obj.attributes[key] = str(number)
                obj.save(update_fields=["attributes"])
                say(
                    f"{'user ' if model is User else ''}{label}: "
                    + (f"{key} {number} was gone, put back" if had is not None else f"given {key} {number}")
                )
            elif isinstance(value, int) and not isinstance(value, bool):
                obj.attributes[key] = str(value)
                obj.save(update_fields=["attributes"])
                say(f"{'user ' if model is User else ''}{label}: {key} {value} stored as text, as LDAP reads it")
            elif not (isinstance(value, str) and value.isdigit()):
                problem(f"{'user ' if model is User else ''}{label}: {key} {value!r} isn't a number")


def unique_numbers():
    """Two accounts or groups with the same number can't be told apart by
    the files they own."""
    seen = {}
    for user in User.objects.filter(attributes__has_key=UID):
        seen.setdefault(str(user.attributes[UID]), []).append(user.username)
    for group in Group.objects.filter(attributes__has_key=GID):
        seen.setdefault(str(group.attributes[GID]), []).append(f"group {group.name}")
    for number, names in sorted(seen.items()):
        if len(names) > 1:
            problem(f"uid/gid number {number} is held by {' and '.join(sorted(names))}; files can't tell them apart")


# ── Groups ─────────────────────────────────────────────────────────────────


def new_admins(name, group):
    """Why config can't make this group an admin group, if it can't: people
    config doesn't put in it would become admins, unseen."""
    if group.is_superuser:
        return None
    inside = Group.objects.filter(pk=group.pk).with_descendants()
    declared = {u["id"] for u in wanted.values() if name in u["groups"]}
    # Compared here, not in the query: people without an ID would be NULL
    # there, and left out.
    strangers = sorted(
        {u.username for u in User.objects.filter(groups__in=inside) if u.attributes.get(ID) not in declared}
    )
    if not strangers:
        return None
    return (
        f"group {name}: making it an admin group would make admins of people config doesn't put in it:"
        f" {', '.join(strangers)}. Remove them from it first."
    )


def apply_groups():
    """Returns the groups people can be put in, by name."""
    rows = sql("select name, group_uuid, admin from firn.declared_group")
    owned = {name: uuid for name, uuid, _ in rows}
    was_admin = {name for name, _, admin in rows if admin}
    for name in sorted(set(owned) - set(wanted_groups)):
        sql("delete from firn.declared_group where name = %s", name)
        say(f"group {name}: no longer declared, left as it is")

    usable = {}
    for name, g in sorted(wanted_groups.items()):
        group = Group.objects.filter(pk=owned[name]).first() if name in owned else None
        if group is not None and group.name != name:
            if Group.objects.filter(name=name).exists():
                problem(f"group {name}: was renamed to {group.name}, and another group has its name now")
                continue
            say(f"group {name}: renamed back from {group.name}")
            group.name = name
            group.save()
        if group is None:
            group = Group.objects.filter(name=name).first()
            if group is None:
                group = Group.objects.create(name=name)
                say(
                    f"group {name}: was deleted, recreated; members config doesn't declare are lost"
                    if name in owned
                    else f"group {name}: created"
                )
            else:
                refused = [new_admins(name, group) if g["admin"] else None]
                have = group.attributes.get(GID)
                if have is not None and str(have) != str(g["gidNumber"]):
                    refused.append(
                        f"group {name}: not taken over, its gidNumber is {have} and config says"
                        f" {g['gidNumber']} (firn-users show-group {name} prints it as config)"
                    )
                if any(refused):
                    for text in filter(None, refused):
                        problem(text)
                    continue
                say(f"group {name}: existed, now declared")
            sql("delete from firn.declared_group where group_uuid = %s", str(group.pk))
        number, have = g["gidNumber"], group.attributes.get(GID)
        usable[name] = group
        refused = claim(number, f"declared-group:{name}", was=f"group:{group.pk}")
        if refused is None:
            refused = next(iter(holders(GID, number, exclude=group)), None)
            refused = refused and f"{refused} has it"
        if refused:
            problem(f"group {name}: gidNumber {refused}")
        elif have != str(number):
            group.attributes[GID] = str(number)
            group.save(update_fields=["attributes"])
            say(f"group {name}: gidNumber {number}" + (f" set from config (was {have})" if have is not None else ""))
        if g["admin"] and name in owned and name not in was_admin:
            refused = new_admins(name, group)
            if refused:
                problem(refused)
                continue
        sql(
            "insert into firn.declared_group (name, group_uuid, admin) values (%s, %s, %s)"
            " on conflict (name) do update set group_uuid = excluded.group_uuid, admin = excluded.admin",
            name, str(group.pk), g["admin"],
        )
        if group.is_superuser != g["admin"]:
            group.is_superuser = g["admin"]
            group.save()
            say(f"group {name}: {'now' if g['admin'] else 'no longer'} an Authentik admin group")
        if not g["admin"]:
            # Being inside an admin group would make its members admins too.
            for parent in list(group.parents.all()):
                if Group.objects.filter(pk=parent.pk).with_ancestors().filter(is_superuser=True).exists():
                    group.parents.remove(parent)
                    say(f"group {name}: taken out of {parent.name}, which gives admin rights")

    # Authentik's own admin group: made by its blueprints, so maybe not yet
    # there on a first start.
    for name in sorted({g for u in wanted.values() for g in u["groups"]} - set(wanted_groups)):
        group = Group.objects.filter(name=name).first()
        if group is None:
            problem(f"group {name}: doesn't exist")
        else:
            usable[name] = group
    return usable


# ── People ─────────────────────────────────────────────────────────────────


def others(user, **query):
    found = User.objects.filter(**query)
    return found.exclude(pk=user.pk) if user is not None and user.pk else found


def attributes_for(u):
    out = {ID: u["id"], MARKER: True, USER_ATTRIBUTE_CHANGE_USERNAME: False}
    if u["uidNumber"] is not None:
        out[UID] = str(u["uidNumber"])
    if u["displayName"] is not None:
        out[USER_ATTRIBUTE_CHANGE_NAME] = False
    if u["email"] is not None:
        out[USER_ATTRIBUTE_CHANGE_EMAIL] = False
    return out


def taken(name, u, user=None):
    """Why this person can't have what config gives them."""
    out = {}
    for other in others(user, username__iexact=name)[:1]:
        out["username"] = f"the username is {other.username}'s"
    if u["email"]:
        for other in others(user, email__iexact=u["email"])[:1]:
            out["email"] = f"the email address {u['email']} is {other.username}'s"
    for other in others(user, **{f"attributes__{ID}": u["id"]})[:1]:
        out["id"] = f"{other.username} has the ID {u['id']} too, so apps can't tell them apart"
    if u["uidNumber"] is not None:
        held = holders(UID, u["uidNumber"], exclude=user)
        if held:
            out["uidNumber"] = f"{held[0]} has the uidNumber {u['uidNumber']}"
    return out


def create(name, u, groups, active, initial_password):
    user = User(
        username=name,
        name=u["displayName"] or name,
        email=u["email"] or "",
        type=UserTypes.INTERNAL,
        path=User.default_path(),
        is_active=active,
        attributes=attributes_for(u),
    )
    user.set_unusable_password()
    user.save()
    if initial_password and u["initialPassword"]:
        with open(os.path.join(os.environ["CREDENTIALS_DIRECTORY"], f"user-{name}")) as f:
            user.set_password(f.read().rstrip("\n"))
        user.save()
    apply_memberships(name, u, user, groups, quiet=True)
    return user


def apply_memberships(name, u, user, groups, quiet=False):
    want = {g for g in u["groups"] if g in groups}
    missing = set(u["groups"]) - want
    if missing:
        problem(f"user {name}: not added to {', '.join(sorted(missing))} (see the group's own message)")
    have = {g.name: g for g in user.groups.all()}
    for g in sorted(want - set(have)):
        user.groups.add(groups[g])
        if not quiet:
            say(f"user {name}: added to {g}")
    # A group that couldn't be applied is left as it is, not taken away.
    for g in sorted(set(have) - want - missing):
        user.groups.remove(have[g])
        say(f"user {name}: removed from {g}, which config doesn't give them")


def apply_managed(name, u, user, groups):
    """Put an owned person back to what config says. Never touches the lock."""
    clash = taken(name, u, user)
    for text in clash.values():
        problem(f"user {name}: {text}")
    changed = []
    if user.username != name and "username" not in clash:
        changed.append(f"username (was {user.username})")
        user.username = name
    if u["email"] is not None and user.email != u["email"] and "email" not in clash:
        changed.append("email")
        user.email = u["email"]
    if u["displayName"] is not None and user.name != u["displayName"]:
        changed.append("display name")
        user.name = u["displayName"]
    attributes = dict(user.attributes)
    want = attributes_for(u)
    if "uidNumber" in clash:
        want.pop(UID, None)
    for flag in FLAGS:
        if flag not in want and attributes.get(flag) is False:
            del attributes[flag]
    attributes.update(want)
    if attributes != user.attributes:
        changed.append("attributes")
        user.attributes = attributes
    if changed:
        user.save()
        say(f"user {name}: {', '.join(changed)} set from config")
    apply_memberships(name, u, user, groups)


def unmark(user):
    """Not firn's any more: drop what only firn puts there."""
    attributes = {
        k: v for k, v in user.attributes.items() if k != MARKER and not (k in FLAGS and v is False)
    }
    if attributes != user.attributes:
        user.attributes = attributes
        user.save()


def adopt(name, u, groups):
    """Someone config declares and firn doesn't own yet. Returns a Person, or
    None when refused."""
    found = User.objects.filter(**{f"attributes__{ID}": u["id"]}).exclude(username=name).first()
    user = User.objects.filter(**{f"attributes__{ID}": u["id"], "username": name}).first()
    if u["builtIn"]:
        holders = User.objects.filter(
            Q(username__iexact=name) | Q(**{f"attributes__{ID}": u["id"]}) | (Q(email__iexact=u["email"]) if u["email"] else Q(pk__in=[]))
        )
        if holders.exists():
            problem(
                f"user {name}: a built-in account, but {', '.join(sorted(h.username for h in holders))} already has"
                " its username, ID or email address. Built-in accounts are never taken over: rename or delete"
                " that account in Authentik."
            )
            return None
    if found is None and user is None:
        clash = taken(name, u)
        if clash:
            hint = ""
            if "username" in clash:
                hint = f"; to declare that account, give it its own ID (firn-users show {name})"
            problem(f"user {name}: not created: {'; '.join(clash.values())}{hint}")
            return None
        user = create(name, u, groups, True, initial_password=True)
        say(f"user {name}: created")
        return Person(u["id"], user.uuid, name, "managed", True)

    differences = []
    if user is None:
        user = found
        differences.append(f"the username is {user.username}")
    elif found is not None:
        differences.append(f"{found.username} has the same ID")
    if user.type not in PEOPLE:
        differences.append(f"it is a {user.type} account, not a person")
    if u["email"] is not None and user.email != u["email"]:
        differences.append(f"the email address is {user.email or 'empty'}")
    if u["displayName"] is not None and user.name != u["displayName"]:
        differences.append(f"the display name is {user.name}")
    have, want = set(user.groups.values_list("name", flat=True)), set(u["groups"])
    if have != want:
        differences.append(f"the groups are {', '.join(sorted(have)) or 'none'}")
    if user.attributes.get(UID) is not None and str(user.attributes[UID]) != str(u["uidNumber"]):
        differences.append(f"the uidNumber is {user.attributes[UID]}")
    differences += [text for key, text in taken(name, u, user).items() if key == "email"]
    if differences:
        problem(
            f"user {name}: not taken over, config and the existing account differ: {'; '.join(differences)}"
            f" (firn-users show {user.username} prints it as config)"
        )
        return None
    apply_managed(name, u, user, groups)
    say(f"user {name}: existed and matches, now declared")
    return Person(u["id"], user.uuid, name, "managed", user.is_active)


def apply_password(name, user):
    """A built-in account's password is always its file's; without a file,
    it has none that works."""
    path = os.path.join(os.environ.get("CREDENTIALS_DIRECTORY", ""), f"password-{name}")
    if os.path.exists(path):
        with open(path) as f:
            password = f.read().rstrip("\n")
        if not password:
            problem(f"user {name}: its passwordFile is empty")
        elif not user.check_password(password):
            user.set_password(password)
            user.save()
            say(f"user {name}: password set from its file")
    elif user.has_usable_password():
        user.set_unusable_password()
        user.save()
        say(f"user {name}: no passwordFile, so no password")


def apply_person(name, u, person, groups):
    current = User.objects.filter(uuid=person.uuid).first() if person else None
    if current is None:
        current = User.objects.filter(**{f"attributes__{ID}": u["id"]}).first()
    refused = claim(u["uidNumber"], f"person:{u['id']}", was=f"user:{current.pk}" if current else None)
    if refused:
        problem(f"user {name}: uidNumber {refused}")
        u = {**u, "uidNumber": None}
    if person is None:
        person = adopt(name, u, groups)
        if person is not None and u["builtIn"]:
            apply_password(name, User.objects.get(uuid=person.uuid))
    else:
        user = User.objects.filter(uuid=person.uuid).first()
        if user is None:
            clash = taken(name, u)
            if clash:
                problem(f"user {name}: was deleted and can't be recreated: {'; '.join(clash.values())}")
                return
            user = create(name, u, groups, person.active, initial_password=False)
            say(
                f"user {name}: was deleted, recreated with the same ID"
                if u["builtIn"]
                else f"user {name}: was deleted, recreated with the same ID and no password;"
                " an admin can send a reset link"
            )
        else:
            if person.state == "removed":
                # firn disabled them, unless an admin had before.
                if person.active and not user.is_active:
                    user.is_active = True
                    user.save()
                say(f"user {name}: declared again" + ("" if person.active else ", still locked by an admin"))
            apply_managed(name, u, user, groups)
        if u["builtIn"]:
            apply_password(name, user)
        person.uuid, person.username, person.state, person.active = user.uuid, name, "managed", user.is_active
    if person is not None:
        person.save()


def people_rows():
    return {r[0]: Person(*r) for r in sql("select id, user_uuid, username, state, active from firn.person")}


def release():
    """Removed from config, then enabled again by an admin: theirs now."""
    for person in people_rows().values():
        if person.state != "removed":
            continue
        user = User.objects.filter(uuid=person.uuid, is_active=True).first()
        if user is not None:
            unmark(user)
            person.delete()
            say(f"user {user.username}: removed from config and enabled in Authentik since, so managed there now")


def remove():
    """Disable people config no longer declares. Nothing else of theirs
    changes."""
    gone = []
    for person in people_rows().values():
        if person.state != "managed" or person.id in by_id:
            continue
        if person.username in wanted:
            problem(
                f"user {person.username}: the ID in config changed (it was {person.id}); IDs are permanent."
                " Put it back. For a different person with the same username, remove this one first"
                " and rename or delete their account."
            )
            continue
        gone.append((person, User.objects.filter(uuid=person.uuid).first()))
    if sum(1 for _, user in gone if user is not None) > cfg["maxRemovals"]:
        problem(
            f"{len(gone)} people left config, more than maxUserRemovals ({cfg['maxRemovals']}), so none was"
            f" disabled: {', '.join(sorted(p.username for p, _ in gone))}"
        )
        return
    for person, user in gone:
        person.state = "removed"
        if user is not None:
            person.active = user.is_active
            user.attributes = {**user.attributes, MARKER: f"removed {datetime.date.today()}"}
            user.is_active = False
            user.save()  # Authentik ends their sessions
            groups = ", ".join(sorted(user.groups.values_list("name", flat=True)))
            say(f"user {user.username}: no longer declared, disabled; still in: {groups or 'no groups'}")
        person.save()


def changed_ids():
    """Declared usernames whose owner is recorded under another ID."""
    return {p.username for p in people_rows().values() if p.state == "managed" and p.id not in by_id and p.username in wanted}


def unique_ids():
    """Authentik refuses a second person with the same ID in its UI and API."""
    if ObjectAttribute is None:
        return
    user_type = ContentType.objects.get_for_model(User)
    if not ObjectAttribute.objects.filter(object_type=user_type, key=ID, enabled=True, is_unique=True).exists():
        ObjectAttribute.objects.update_or_create(
            object_type=user_type,
            key=ID,
            enabled=True,
            defaults={
                "label": "Permanent ID",
                "type": ObjectAttribute.AttributeType.TEXT,
                "is_unique": True,
            },
        )


def give_ids():
    """Everyone gets an ID, those made in Authentik's UI too: it's what apps
    know a person by. The sign-in to an app gives one as well (firn-give-id),
    so this only catches people who haven't signed in to one yet."""
    for user in User.objects.filter(type__in=PEOPLE).exclude(attributes__has_key=ID):
        user.attributes[ID] = str(uuid.uuid4())
        user.save(update_fields=["attributes"])
        say(f"user {user.username}: given an ID, {user.attributes[ID]}")


def reserved_names():
    """Names held for accounts that don't exist yet, and names with a prefix
    only what firn and stratus ship may use: nobody else may have them."""
    owned = {p.uuid for p in people_rows().values()}
    for user in User.objects.exclude(uuid__in=owned):
        if user.username.lower() in reserved:
            problem(
                f"user {user.username}: the username is reserved (reservedUsernames), for an account config"
                " will make. Rename this one in Authentik."
            )
        elif prefixes and user.username.lower().startswith(prefixes):
            problem(
                f"user {user.username}: names starting with {', '.join(prefixes)} are for accounts firn and"
                " stratus ship. Rename this one in Authentik."
            )
    if prefixes:
        for group in Group.objects.exclude(name__in=list(wanted_groups)):
            if group.name.lower().startswith(prefixes):
                problem(
                    f"group {group.name}: names starting with {', '.join(prefixes)} are for groups firn and"
                    " stratus ship. Rename this one in Authentik."
                )


def rights():
    """Roles given in Authentik to declared people and groups. Config doesn't
    manage them, so they're only reported."""
    try:
        from guardian.models import RoleModelPermission, RoleObjectPermission
    except ImportError:
        return set()

    def grants(role):
        return RoleModelPermission.objects.filter(role=role).exists() or RoleObjectPermission.objects.filter(role=role).exists()

    def label(role):
        if role.name in cfg["ownRoles"]:
            return None
        if role.name.startswith((MANAGED_ROLE_PREFIX_USER, MANAGED_ROLE_PREFIX_GROUP)):
            return "permissions given directly" if grants(role) else None
        return f'role "{role.name}"'

    out = set()
    for person in people_rows().values():
        user = User.objects.filter(uuid=person.uuid).first()
        if person.state != "managed" or user is None or not hasattr(user, "roles"):
            continue
        for role in user.roles.all():
            what = label(role)
            if what:
                out.add(f"user {person.username}: {what}, in Authentik")
    for name, group_uuid, _ in sql("select name, group_uuid, admin from firn.declared_group"):
        group = Group.objects.filter(pk=group_uuid).first()
        if group is None or not hasattr(group, "roles"):
            continue
        for role in group.all_roles():
            what = label(role)
            if what:
                via = "" if group.roles.filter(pk=role.pk).exists() else " (from a group it's inside)"
                out.add(f"group {name}: {what}{via}, in Authentik; its members have it")
    return out


def notes(found):
    before = {r[0] for r in sql("select text from firn.notice")}
    for text in sorted(found - before):
        say(f"NOTE {text}. Config doesn't manage roles; remove it in Authentik if it shouldn't be there")
        sql("insert into firn.notice (text) values (%s)", text)
    for text in before - found:
        sql("delete from firn.notice where text = %s", text)


def run():
    with transaction.atomic():
        # One at a time, firn-users included.
        sql("select pg_advisory_xact_lock(hashtext('firn.users'))")
        if not tables():
            return
        unique_ids()
        groups = apply_groups()
        release()
        id_changed = changed_ids()
        remove()
        rows = people_rows()
        # Again while it helps: a rename can free a name someone else gets.
        todo = {name: u for name, u in sorted(wanted.items()) if name not in id_changed}
        while todo:
            failed, before = {}, list(problems)
            for name, u in todo.items():
                count = len(problems)
                try:
                    with transaction.atomic():
                        apply_person(name, u, rows.get(u["id"]), groups)
                except Exception as e:  # noqa: BLE001
                    problem(f"user {name}: {type(e).__name__}: {e}")
                if len(problems) > count:
                    failed[name] = u
            if not failed or len(failed) == len(todo):
                break
            todo = failed
            problems[:] = before
            rows = people_rows()
        owned = [p.uuid for p in people_rows().values()]
        for user in User.objects.filter(attributes__has_key=MARKER).exclude(uuid__in=owned):
            unmark(user)
            say(f"user {user.username}: marked as managed by config but isn't, marker removed")
        give_ids()
        give_numbers()
        unique_numbers()
        reserved_names()
        notes(rights())


# Authentik's own admin group only exists once its blueprints applied.
builtin = {g for u in wanted.values() for g in u["groups"]} - set(wanted_groups)
for _ in range(60):
    if Group.objects.filter(name__in=builtin).count() == len(builtin):
        break
    time.sleep(2)

run()
for text in problems:
    say(f"PROBLEM {text}")
if problems:
    raise SystemExit(1)
