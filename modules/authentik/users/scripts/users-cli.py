# The firn-users command, inside `manage.py shell`. FIRN_ACTION: list, show,
# show-group or unlock; FIRN_USER: the user or group name for the last three. Lines for the person
# at the terminal start with "FIRN ".
import json
import os
import re

from django.db import connection, transaction

from authentik.core.models import Group, User, UserTypes

action, name = os.environ["FIRN_ACTION"], os.environ.get("FIRN_USER", "")


def say(text=""):
    print(f"FIRN {text}", flush=True)


def fail(text):
    say(text)
    raise SystemExit(1)


def states():
    with connection.cursor() as c:
        c.execute("select to_regclass('firn.person') is not null")
        if not c.fetchone()[0]:
            return {}
        c.execute("select user_uuid, state from firn.person")
        return dict(c.fetchall())


def nix(value):
    return json.dumps(value, ensure_ascii=False).replace("${", "\\${")


def named():
    user = User.objects.filter(username=name).first()
    if user is None:
        fail(f"no user {name}")
    return user


if action == "list":
    owned = states()
    for user in User.objects.filter(type__in=(UserTypes.INTERNAL, UserTypes.EXTERNAL)).order_by("username"):
        what = {"managed": "config", "removed": "removed from config"}.get(owned.get(user.uuid), "Authentik")
        say(
            f"{user.username}\t{what}\t{'active' if user.is_active else 'disabled'}"
            f"\t{user.attributes.get('upn', 'no ID')}\t{user.attributes.get('uidNumber', 'no uidNumber')}"
        )
    with connection.cursor() as c:
        c.execute("select to_regclass('firn.notice') is not null")
        noticed = c.fetchone()[0]
        if noticed:
            c.execute("select text from firn.notice order by 1")
            found = [r[0] for r in c.fetchall()]
            if found:
                say()
                say("Given in Authentik, not by config:")
                for text in found:
                    say(f"  {text}")
elif action == "show":
    user = named()
    if not user.attributes.get("upn") or not str(user.attributes.get("uidNumber", "")).isdigit():
        fail(
            f"{name} has no ID or uidNumber yet. They get them from firn-users within minutes"
            " (systemctl start firn-users); then run this again."
        )
    key = name if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_'-]*", name) else nix(name)
    say(f"services.firn.authentik.users.{key} = {{")
    say(f"  id = {nix(user.attributes['upn'])};")
    say(f"  uidNumber = {int(user.attributes['uidNumber'])};")
    if user.email:
        say(f"  email = {nix(user.email)};")
    say(f"  displayName = {nix(user.name)};")
    groups = " ".join(nix(g) for g in sorted(user.groups.values_list("name", flat=True)))
    say(f"  groups = [ {groups} ];" if groups else "  groups = [ ];")
    say("};")
elif action == "show-group":
    group = Group.objects.filter(name=name).first()
    if group is None:
        fail(f"no group {name}")
    if not str(group.attributes.get("gidNumber", "")).isdigit():
        fail(f"{name} has no gidNumber yet. firn-users gives one within minutes; then run this again.")
    key = name if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_'-]*", name) else nix(name)
    say(f"services.firn.authentik.groups.{key} = {{")
    say(f"  gidNumber = {int(group.attributes['gidNumber'])};")
    if group.is_superuser:
        say("  admin = true;")
    say("};")
elif action == "unlock":
    with transaction.atomic():
        user = named()
        if user.is_active:
            fail(f"{name} isn't locked")
        if states().get(user.uuid) == "removed":
            say(f"{name} was removed from config: unlocked, they're managed in Authentik from now on")
        user.is_active = True
        user.save()
        # So a deletion before firn-users next runs doesn't bring them back locked.
        if states().get(user.uuid) == "managed":
            with connection.cursor() as c:
                c.execute("update firn.person set active = true where user_uuid = %s", [str(user.uuid)])
    say(f"{name} unlocked")
