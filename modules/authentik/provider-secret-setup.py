# Sets an OAuth2 provider's client secret to the one from the file, once its
# blueprint has made the provider. Authentik stores it as plain text, so
# writing the field is enough. Safe to run again.
import os
import time
from authentik.providers.oauth2.models import OAuth2Provider

name = os.environ["PROVIDER_NAME"]
secret = open(os.environ["CREDENTIALS_DIRECTORY"] + "/secret").read().rstrip("\n")

provider = None
for _ in range(90):
    try:
        provider = OAuth2Provider.objects.get(name=name)
        break
    except OAuth2Provider.DoesNotExist:
        time.sleep(2)

if provider is None:
    raise SystemExit(
        f"OAuth2Provider {name!r} did not exist after 180s (blueprint not applied?)"
    )

if provider.client_secret == secret:
    print(f"provider {name}: client_secret already in sync")
else:
    provider.client_secret = secret
    provider.save(update_fields=["client_secret"])
    print(f"provider {name}: client_secret overwritten")
