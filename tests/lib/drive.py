# Drives Authentik's flow executor API as the browser does, answering
# second-factor steps with TOTP. Prints {"steps": [...], "final": ...,
# "secret": ...}: each step is the challenge after a form was sent.
#   drive.py BASE join SLUG ITOKEN|- FORMS_JSON
#   drive.py BASE login USERNAME PASSWORD [SECRET]
#   drive.py BASE link URL PASSWORD
#   drive.py BASE authorize USERNAME PASSWORD CLIENT_ID CLIENT_SECRET REDIRECT
# authorize signs in, then signs in to an OIDC app as it would, and adds
# "claims": what the app's ID token says (sub, ...), or null if refused.
import base64, hashlib, hmac, http.cookiejar, json, struct, sys, time
import urllib.error, urllib.parse, urllib.request

base, mode = sys.argv[1:3]
jar = http.cookiejar.CookieJar()
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
steps = []

def call(api, data=None):
    headers = {"Content-Type": "application/json"}
    csrf = next((c.value for c in jar if c.name == "authentik_csrf"), None)
    if csrf:
        headers["X-authentik-CSRF"] = csrf
    body = json.dumps(data).encode() if data is not None else None
    with opener.open(urllib.request.Request(api, data=body, headers=headers)) as r:
        ch = json.load(r)
    if data is not None:
        steps.append(ch)
    return ch

def totp(secret):
    # A code from a time step no code was sent for yet.
    time.sleep(30 - time.time() % 30 + 1)
    key = base64.b32decode(secret + "=" * (-len(secret) % 8), casefold=True)
    mac = hmac.new(key, struct.pack(">Q", int(time.time()) // 30), hashlib.sha1).digest()
    o = mac[-1] & 15
    return "%06d" % ((struct.unpack(">I", mac[o:o + 4])[0] & 0x7FFFFFFF) % 1000000)

def factors(api, ch, secret=None):
    for _ in range(6):
        c = ch["component"]
        if c == "ak-stage-authenticator-totp":
            query = urllib.parse.urlparse(ch["config_url"]).query
            secret = urllib.parse.parse_qs(query)["secret"][0]
            ch = call(api, {"component": c, "code": totp(secret)})
        elif c == "ak-stage-authenticator-validate" and not ch.get("device_challenges") and ch.get("configuration_stages"):
            ch = call(api, {"component": c, "selected_stage": ch["configuration_stages"][0]["pk"]})
        elif c == "ak-stage-authenticator-validate" and secret and not ch.get("response_errors"):
            ch = call(api, {"component": c, "code": totp(secret)})
        else:
            break
    return ch, secret

def flow(slug, query=""):
    return f"{base}/api/v3/flows/executor/{slug}/?query={urllib.parse.quote(query)}"

secret = None
if mode == "join":
    slug, itoken, forms = sys.argv[3], sys.argv[4], json.loads(sys.argv[5])
    api = flow(slug, "" if itoken == "-" else "itoken=" + itoken)
    ch = call(api)
    for form in forms:
        if ch["component"] != "ak-stage-prompt":
            break
        form = {"password_repeat": form.get("password", ""), **form}
        ch = call(api, {"component": "ak-stage-prompt", **form})
    ch, secret = factors(api, ch)
elif mode in ("login", "authorize"):
    username, password = sys.argv[3:5]
    secret = sys.argv[5] if mode == "login" and len(sys.argv) > 5 else None
    api = flow("default-authentication-flow")
    ch = call(api)
    ch = call(api, {"component": ch["component"], "uid_field": username})
    if ch["component"] == "ak-stage-password":
        ch = call(api, {"component": ch["component"], "password": password})
    ch, secret = factors(api, ch, secret)
else:
    url, password = sys.argv[3:5]
    parts = urllib.parse.urlparse(url)
    api = flow(parts.path.rstrip("/").split("/")[-1], parts.query)
    ch = call(api)
    if ch["component"] == "ak-stage-prompt":
        ch = call(api, {"component": "ak-stage-prompt", "password": password, "password_repeat": password})
    ch, secret = factors(api, ch)
result = {"steps": steps, "final": ch, "secret": secret}
if mode == "authorize":
    client_id, client_secret, redirect = sys.argv[5:8]
    query = urllib.parse.urlencode({
        "client_id": client_id, "redirect_uri": redirect, "response_type": "code",
        "scope": "openid email profile", "state": "firn-test",
    })
    # The authorize view sends the browser back to the app with a code, or
    # to the consent flow (planned into the session), which then does.
    class Stay(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None
    stay = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar), Stay)
    try:
        stay.open(f"{base}/application/o/authorize/?{query}").read()
        to = ""
    except urllib.error.HTTPError as e:
        to = e.headers.get("Location", "")
    if to.startswith(redirect):
        ch = {"component": "xak-flow-redirect", "to": to}
    else:
        ch = call(flow("default-provider-authorization-implicit-consent", query))
    result["final"] = ch
    result["claims"] = None
    if ch.get("component") == "xak-flow-redirect" and ch["to"].startswith(redirect):
        code = urllib.parse.parse_qs(urllib.parse.urlparse(ch["to"]).query)["code"][0]
        body = urllib.parse.urlencode({
            "grant_type": "authorization_code", "code": code, "redirect_uri": redirect,
            "client_id": client_id, "client_secret": client_secret,
        }).encode()
        with opener.open(urllib.request.Request(f"{base}/application/o/token/", data=body)) as r:
            token = json.load(r)
        payload = token["id_token"].split(".")[1]
        result["claims"] = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps(result))
