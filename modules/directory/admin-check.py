"""Check that lldap's built-in admin still works: argv[1] is the client config.

Fails when the configured password no longer signs in, when the account is
no longer an admin, or when it isn't the account first recorded. Failing
starts the repair (see default.nix). An lldap that doesn't answer is not the
admin's problem: nothing to do.
"""

import json
import os
import sys
import urllib.error

from lldap import Lldap, LldapError

cfg = json.load(open(sys.argv[1]))
creds = os.environ["CREDENTIALS_DIRECTORY"]
name = cfg["adminUsername"]

with open(os.path.join(creds, "admin-password")) as f:
    password = f.read().rstrip("\n")
with open(os.path.join(creds, "admin-identity")) as f:
    expected = json.load(f).get(name)

try:
    ld = Lldap(cfg, password)
except urllib.error.HTTPError as e:
    if e.code in (401, 403, 404):
        sys.exit("admin account %s can't sign in with the configured password" % name)
    raise
except LldapError as e:
    print("%s; nothing checked" % e)
    sys.exit(0)

try:
    user = ld.gql(
        "query($u: String!) { user(userId: $u) { uuid groups { displayName } } }", {"u": name}
    )["user"]
finally:
    ld.close()

if "lldap_admin" not in [g["displayName"] for g in user["groups"]]:
    sys.exit("admin account %s is no longer in lldap_admin" % name)
if expected and user["uuid"] != expected["uuid"]:
    sys.exit("admin account %s was deleted and recreated" % name)
