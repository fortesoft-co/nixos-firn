# Join flow, expression policy: is the invitation that opened the flow one
# firn accepts? Authentik runs this file as the body of a function (hence the
# top-level `return`), with `request`, `ak_message` and `ak_logger` defined;
# Nix puts FIRN, the settings, in front of it.
#
# Authentik copies everything in an invitation's fixed data into the new
# account, so an inviter could otherwise make an account with any ID,
# attributes or type. Only these keys may be there; firn sets the ID itself.
from datetime import timedelta

from django.utils import timezone

ALLOWED = {"username", "name", "email", "groups"}

invitation = request.context.get("invitation")
if invitation is None:
    ak_message("This page only works from an invitation link.")
    return False

why = []
data = invitation.fixed_data if isinstance(invitation.fixed_data, dict) else {"": invitation.fixed_data}
extra = sorted(set(data) - ALLOWED)
if extra:
    why.append(f"it sets {', '.join(extra)}, which an invitation can't")
groups = data.get("groups") or []
if isinstance(groups, str):
    groups = [groups]
if not isinstance(groups, list) or not all(isinstance(g, str) for g in groups):
    why.append("its groups aren't a list of names")
else:
    refused = sorted(set(groups) - set(FIRN["offered"]))
    if refused:
        why.append(f"it gives {', '.join(refused)}, which invitations don't offer")
if not invitation.single_use:
    why.append("it isn't single use")
latest = timezone.now() + timedelta(days=FIRN["days"])
if not invitation.expiring or invitation.expires is None or invitation.expires > latest:
    why.append(f"it's valid for more than {FIRN['days']} days")
creator = invitation.created_by
if not creator.is_active or not (
    creator.is_superuser or creator.has_perm("authentik_stages_invitation.add_invitation")
):
    why.append(f"{creator.username} can no longer invite")

if why:
    ak_logger.warning("firn join: invitation refused", invitation=invitation.name, why=why)
    ak_message(f"This invitation can't be used: {'; '.join(why)}. Ask for a new one.")
    return False
return True
