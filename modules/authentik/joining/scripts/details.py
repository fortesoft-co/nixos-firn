# Join flow, expression policy validating the form: username and email.
# Runs as the body of a function, like invitation.py. FIRN["held"] are the
# usernames config declares or reserves, FIRN["heldEmails"] the declared
# emails, all lowercase: nobody can join under them, created yet or not.
# FIRN["heldNamesDir"] has a file per app listing the names it still has
# accounts under (services.firn.appAccess), so nobody joins into someone
# else's old account.
import os
import re

from authentik.core.models import User

data = request.context.get("prompt_data") or {}
username = data.get("username") or ""
email = (data.get("email") or "").strip()
ok = True

lower = username.lower()


def held_by_an_app(name):
    try:
        entries = os.listdir(FIRN["heldNamesDir"])
    except FileNotFoundError:
        return False
    for entry in entries:
        if entry.startswith("."):
            continue
        try:
            with open(os.path.join(FIRN["heldNamesDir"], entry)) as f:
                if name in (line.strip() for line in f):
                    return True
        except OSError:
            continue
    return False


if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,149}", username):
    ak_message("Use letters, digits, dots, dashes and underscores, starting with a letter or digit.")
    ok = False
elif (
    lower in ("akadmin", "authentik")
    or lower.startswith("ak-")
    or any(lower.startswith(p) for p in FIRN["reservedPrefixes"])
    or lower in FIRN["held"]
    or held_by_an_app(lower)
    or User.objects.filter(username__iexact=username).exists()
):
    ak_message("That username is taken.")
    ok = False

if email and (email.lower() in FIRN["heldEmails"] or User.objects.filter(email__iexact=email).exists()):
    ak_message("That email address is already used by another account.")
    ok = False

return ok
