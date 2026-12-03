# Join flow, expression policy run once the account is written: gives it its
# ID and its groups. True when done; on False the flow shows an error.
# Runs as the body of a function, like invitation.py.
#
# The ID and uid number are set here, last, whatever the form or invitation
# held: "upn" is the attribute firn's users.py keeps IDs in, and the number
# comes from firn.give_number, as firn-users gives them. The groups are members and
# those the invitation gives (already checked against FIRN["offered"]),
# found through firn's record of the groups config declares.
import uuid

from django.db import connection

from authentik.core.models import Group, User

pending = request.context.get("pending_user")
if pending is None or not pending.pk:
    return False
user = User.objects.get(pk=pending.pk)

invitation = request.context.get("invitation")
groups = (invitation.fixed_data.get("groups") if invitation else None) or []
if isinstance(groups, str):
    groups = [groups]
names = [FIRN["members"]] + [g for g in groups if g in FIRN["offered"] and g != FIRN["members"]]
with connection.cursor() as cursor:
    cursor.execute("select name, group_uuid from firn.declared_group where name = any(%s)", [names])
    found = dict(cursor.fetchall())
missing = [n for n in names if n not in found]
if missing:
    # Not finished: remove it, so the name can be used once this is fixed.
    ak_logger.error("firn join: groups missing, account removed", user=user.username, missing=missing)
    user.delete()
    ak_message("Your account could not be created. Ask for a new invitation.")
    return False

user.attributes["upn"] = str(uuid.uuid4())
with connection.cursor() as cursor:
    cursor.execute("select firn.give_number(%s)", [f"user:{user.pk}"])
    user.attributes["uidNumber"] = str(cursor.fetchone()[0])
user.save(update_fields=["attributes"])
user.groups.add(*Group.objects.filter(pk__in=found.values()))
ak_logger.info("firn join: account created", user=user.username, groups=names)
return True
