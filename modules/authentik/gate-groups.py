# Once the groups apps are limited to exist, has the blueprints naming them
# applied again (GATE: their names, as JSON).
import json
import os
import time
from hashlib import sha512
from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.tasks import apply_blueprint
from authentik.core.models import Group

gate = json.loads(os.environ["GATE"])


def pending():
    out = []
    for path in gate["blueprints"]:
        b = BlueprintInstance.objects.filter(path=path).first()
        if b is None:
            out.append((path, None))
        elif b.status != "successful" or b.last_applied_hash != sha512(b.retrieve().encode()).hexdigest():
            out.append((path, b))
    return out


left = []
for i in range(120):
    have = set(Group.objects.filter(name__in=gate["groups"]).values_list("name", flat=True))
    left = sorted(set(gate["groups"]) - have)
    if not left:
        waiting = pending()
        if not waiting:
            break
        left = [path for path, _ in waiting]
        # Give a run already queued time to finish before asking again.
        if i % 5 == 0:
            for path, b in waiting:
                if b is not None:
                    print(f"{path}: applying again, its groups are here", flush=True)
                    apply_blueprint.send(b.pk)
    time.sleep(2)
else:
    raise SystemExit("still waiting after 240s for: " + ", ".join(left))
