"""nginx auth_request target: may this request to /api/v3/core/users/<pk>/ or
/api/v3/core/groups/<pk>/ go through? One instance per connection
(firn-authentik-delete-check@), the connection as stdin/stdout, running as
the Authentik server does.

  argv[1]  manage.py   argv[2]  the query, exec'd in `manage.py shell`

Anything but DELETE passes at once. A DELETE of something config or the
directory owns is refused (403); the query says whether it does. When the
answer can't be had, the deletion is refused too (500).
"""

import os
import re
import subprocess
import sys

manage_py, query = sys.argv[1:3]


def reply(status, reason):
    sys.stdout.write(
        f"HTTP/1.1 {status} {reason}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    )
    sys.stdout.flush()
    raise SystemExit(0)


sys.stdin.readline()  # request line: nginx's subrequest, not the client's
headers = {}
for line in sys.stdin:
    line = line.rstrip("\r\n")
    if not line:
        break
    key, _, value = line.partition(":")
    headers[key.strip().lower()] = value.strip()

if headers.get("x-original-method") != "DELETE":
    reply(204, "No Content")

match = re.fullmatch(
    r"/api/v3/core/(?:(users)/([0-9]{1,18})|(groups)/([0-9a-fA-F-]{32,36}))/(\?.*)?",
    headers.get("x-original-uri", ""),
)
if not match:
    reply(403, "Forbidden")
kind, pk = (match.group(1), match.group(2)) if match.group(1) else (match.group(3), match.group(4))

try:
    result = subprocess.run(
        [manage_py, "shell", "-c", f'exec(open("{query}").read())'],
        env={**os.environ, "OBJECT_KIND": kind, "OBJECT_PK": pk},
        capture_output=True,
        text=True,
        timeout=50,
    )
    answer = next(
        (l.split()[1] for l in result.stdout.splitlines() if l.startswith("OWNED ")), None
    )
except (OSError, subprocess.SubprocessError) as e:
    print(f"{kind} {pk}: check failed ({e}); deletion refused", file=sys.stderr)
    reply(500, "Internal Server Error")

if answer == "yes":
    print(f"{kind} {pk}: deletion refused", file=sys.stderr)
    reply(403, "Forbidden")
if answer == "no":
    reply(204, "No Content")
print(f"{kind} {pk}: no answer from Authentik; deletion refused: {result.stderr[-500:]}", file=sys.stderr)
reply(500, "Internal Server Error")
