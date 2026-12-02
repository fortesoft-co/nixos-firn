# Join flow, expression policy validating the form: username and email.
# Runs as the body of a function, like invitation.py. FIRN["held"] are the
# usernames config declares or reserves, FIRN["heldEmails"] the declared
# emails, all lowercase: nobody can join under them, created yet or not.
import re

from authentik.core.models import User

data = request.context.get("prompt_data") or {}
username = data.get("username") or ""
email = (data.get("email") or "").strip()
ok = True

lower = username.lower()
if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,149}", username):
    ak_message("Use letters, digits, dots, dashes and underscores, starting with a letter or digit.")
    ok = False
elif (
    lower in ("akadmin", "authentik")
    or lower.startswith("ak-")
    or lower in FIRN["held"]
    or User.objects.filter(username__iexact=username).exists()
):
    ak_message("That username is taken.")
    ok = False

if email and (email.lower() in FIRN["heldEmails"] or User.objects.filter(email__iexact=email).exists()):
    ak_message("That email address is already used by another account.")
    ok = False

return ok
