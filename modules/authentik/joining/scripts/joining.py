# Applies services.firn.authentik.joining to Authentik. Run inside
# `manage.py shell` by firn-joining.service, after firn-users and on a timer:
#
#   FIRN_JOINING   the settings, as JSON (nothing secret in it)
#
# - The inviters' role: exactly the rights to invite, given to the group
#   `firn_inviters`. Rights added to the role in Authentik are taken away again.
# - Invitations: every one single use, valid for at most `days` from when
#   firn first sees it. The join flow refuses one that isn't, too; this makes
#   the links people were sent behave as they will at join time.
# - Closed: the join flow and every invitation are removed, and the
#   inviters' role has no rights (`permissions` is empty then).
#
# Problems are listed at the end and fail the unit.
import json
import os
from datetime import timedelta

from django.db import connection
from django.utils import timezone

from authentik.core.models import Group
from authentik.flows.models import Flow, FlowStageBinding, Stage
from authentik.policies.models import Policy
from authentik.rbac.models import Role
from authentik.stages.invitation.models import Invitation
from authentik.stages.prompt.models import Prompt
from guardian.models import RoleModelPermission, RoleObjectPermission

cfg = json.loads(os.environ["FIRN_JOINING"])
MFA_STAGE = "default-authentication-mfa-validation"
problems = []


def say(text):
    print(text, flush=True)


def declared_group(name):
    """A group config declares, as firn-users recorded it."""
    with connection.cursor() as cursor:
        cursor.execute("select to_regclass('firn.declared_group') is not null")
        if not cursor.fetchone()[0]:
            return None
        cursor.execute("select group_uuid from firn.declared_group where name = %s", [name])
        row = cursor.fetchone()
    return Group.objects.filter(pk=row[0]).first() if row else None


def perm_name(p):
    return f"{p.permission.content_type.app_label}.{p.permission.codename}"


def apply_role(flow):
    role, made = Role.objects.get_or_create(name=cfg["role"])
    if made:
        say(f"role {role.name}: created")
    want = set(cfg["permissions"])
    have = {perm_name(p) for p in RoleModelPermission.objects.filter(role=role).select_related("permission__content_type")}
    if want - have:
        role.assign_perms(sorted(want - have))
        if not made:
            say(f"role {role.name}: given back {', '.join(sorted(want - have))}")
    if have - want:
        role.remove_perms(sorted(have - want))
        say(f"role {role.name}: removed {', '.join(sorted(have - want))}, added in Authentik")

    # On objects: only seeing the join flow, so inviters can pick it.
    keep = None
    for p in RoleObjectPermission.objects.filter(role=role).select_related("permission__content_type"):
        if flow is not None and perm_name(p) == "authentik_flows.view_flow" and p.object_pk == str(flow.pk):
            keep = p
            continue
        say(f"role {role.name}: removed {perm_name(p)} on one object, added in Authentik")
        p.delete()
    if flow is not None and keep is None:
        role.assign_perms("authentik_flows.view_flow", flow)

    group = declared_group(cfg["inviters"])
    if group is None:
        problems.append(f"group {cfg['inviters']}: not made yet (by firn-users.service), so nobody in it can invite")
    elif not group.roles.filter(pk=role.pk).exists():
        group.roles.add(role)
        say(f"group {group.name}: given role {role.name}")


def limit_invitations():
    latest = timezone.now() + timedelta(days=cfg["days"])
    for invitation in Invitation.objects.all():
        changed = []
        if not invitation.single_use:
            invitation.single_use = True
            changed.append("single use")
        if not invitation.expiring or invitation.expires is None or invitation.expires > latest:
            invitation.expiring = True
            invitation.expires = latest
            changed.append(f"valid until {latest:%Y-%m-%d %H:%M} UTC")
        if changed:
            invitation.save()
            say(f"invitation {invitation.name} (by {invitation.created_by.username}): now {', '.join(changed)}")


def close():
    """Joining is closed: no join flow, no invitations."""
    count = Invitation.objects.including_expired().count()
    if count:
        Invitation.objects.including_expired().delete()
        say(f"removed {count} invitation(s): joining is closed")
    flow = Flow.objects.filter(slug=cfg["slug"]).first()
    if flow is not None:
        stages = list(FlowStageBinding.objects.filter(target=flow).values_list("stage", flat=True))
        flow.delete()
        # Its own stages, fields and policies; not the shared MFA stage.
        for stage in Stage.objects.filter(pk__in=stages, name__startswith=cfg["prefix"]).select_subclasses():
            stage.delete()
        say(f"removed the join flow {cfg['slug']}: joining is closed")
    Prompt.objects.filter(name__startswith=cfg["prefix"]).delete()
    # One at a time, as their own kind: deleting the shared base rows alone
    # leaves the kind's own rows pointing at nothing, which the database
    # refuses.
    for policy in Policy.objects.filter(name__startswith=cfg["prefix"]).select_subclasses():
        policy.delete()


def run():
    # One at a time: the timer's run and a switch's can meet.
    with connection.cursor() as cursor:
        cursor.execute("select pg_advisory_lock(hashtext('firn.joining'))")
    flow = Flow.objects.filter(slug=cfg["slug"]).first()
    if cfg["mode"] == "closed":
        close()
        flow = None
    else:
        limit_invitations()
    if not cfg["mfa"]:
        # MFA no longer enforced: joining and reset links no longer set up a
        # second factor.
        for slug in (cfg["slug"], cfg["recoverySlug"]):
            if FlowStageBinding.objects.filter(target__slug=slug, stage__name=MFA_STAGE).delete()[0]:
                say(f"flow {slug}: no longer sets up a second factor (MFA isn't enforced)")
    apply_role(flow)
    if problems:
        for text in problems:
            say(f"PROBLEM {text}")
        raise SystemExit(1)


run()
