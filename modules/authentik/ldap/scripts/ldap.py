# Who may search over LDAP, applied to Authentik (FIRN_LDAP: JSON with the
# provider's slug, the role's name, the search accounts, whether MFA is
# enforced). Run inside `manage.py shell` by firn-ldap.service.
#
# - The role: exactly `search_full_directory` on the provider, nothing
#   else; rights added in Authentik are taken away again.
# - Held by exactly the search accounts: given to them, taken from anyone
#   else, people and groups.
# - The code stage leaves the flow once MFA isn't enforced (blueprints only
#   add).
import json
import os
import time

from authentik.core.models import Group, User
from authentik.flows.models import FlowStageBinding
from authentik.providers.ldap.models import LDAPProvider
from authentik.rbac.models import Role
from django.db import connection
from guardian.models import RoleModelPermission, RoleObjectPermission

cfg = json.loads(os.environ["FIRN_LDAP"])
SEARCH = "authentik_providers_ldap.search_full_directory"
problems = []

# One at a time: the timer's run and a switch's can meet.
with connection.cursor() as cursor:
    cursor.execute("select pg_advisory_lock(hashtext('firn.ldap'))")


def say(text):
    print(text, flush=True)


def perm_name(p):
    return f"{p.permission.content_type.app_label}.{p.permission.codename}"


provider = None
for _ in range(60):
    provider = LDAPProvider.objects.filter(name=cfg["slug"]).first()
    if provider is not None:
        break
    time.sleep(2)
if provider is None:
    raise SystemExit(f"LDAP provider {cfg['slug']} isn't there after 120s (its blueprint not applied?)")

role, made = Role.objects.get_or_create(name=cfg["role"])
if made:
    say(f"role {role.name}: created")
for p in RoleModelPermission.objects.filter(role=role).select_related("permission__content_type"):
    say(f"role {role.name}: removed {perm_name(p)}, added in Authentik")
    p.delete()
kept = False
for p in RoleObjectPermission.objects.filter(role=role).select_related("permission__content_type"):
    if perm_name(p) == SEARCH and p.object_pk == str(provider.pk):
        kept = True
        continue
    say(f"role {role.name}: removed {perm_name(p)} on one object, added in Authentik")
    p.delete()
if not kept:
    role.assign_perms(SEARCH, provider)
    if not made:
        say(f"role {role.name}: given back searching {cfg['slug']}")

want = set(cfg["searchAccounts"])
for user in User.objects.filter(roles=role).exclude(username__in=want):
    user.roles.remove(role)
    say(f"user {user.username}: role {role.name} taken away, given in Authentik")
for group in Group.objects.filter(roles=role):
    group.roles.remove(role)
    say(f"group {group.name}: role {role.name} taken away, given in Authentik")
for name in sorted(want):
    user = User.objects.filter(username=name).first()
    if user is None:
        problems.append(f"user {name}: not made yet (by firn-users.service), so it can't search")
    elif not user.roles.filter(pk=role.pk).exists():
        user.roles.add(role)
        say(f"user {name}: may search over LDAP")

if not cfg["mfa"]:
    if FlowStageBinding.objects.filter(target__slug=cfg["slug"], stage__name=f"{cfg['slug']}-code").delete()[0]:
        say(f"flow {cfg['slug']}: no longer asks for a code (MFA isn't enforced)")

for text in problems:
    say(f"PROBLEM {text}")
if problems:
    raise SystemExit(1)
