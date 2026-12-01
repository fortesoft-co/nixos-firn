# Registers an outpost and sets its token to the one from the file. Safe to
# run again.
import os
from authentik.outposts.models import Outpost, OutpostType
key = open(os.environ["CREDENTIALS_DIRECTORY"] + "/secret").read().rstrip("\n")
name = os.environ["OUTPOST_NAME"]
otype = os.environ["OUTPOST_TYPE"]
type_map = {"proxy": OutpostType.PROXY, "ldap": OutpostType.LDAP}
outpost, created = Outpost.objects.get_or_create(
    name=name,
    defaults={"type": type_map[otype]},
)
# Set authentik_host in the outpost config (the admin UI reads this;
# AUTHENTIK_HOST env var overrides at runtime but the stored config is
# what the UI displays — without it the outpost shows a "domain not
# configured" warning).
config = outpost.config
config.authentik_host = os.environ.get("OUTPOST_HOST", "http://localhost:9000")
browser = os.environ.get("OUTPOST_HOST_BROWSER")
if browser:
    config.authentik_host_browser = browser
outpost.config = config
outpost.save()
token = outpost.token
token.key = key
token.save()
print(f"Outpost {name}: token set (created={created})")
