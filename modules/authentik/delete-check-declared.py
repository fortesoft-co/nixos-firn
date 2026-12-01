# Prints "OWNED yes|no": does config declare the user or group OBJECT_PK
# (OBJECT_KIND: users, groups)? Someone removed from config can be deleted.
# exec'd inside `manage.py shell` by delete-check.py.
import os

from django.db import connection

from authentik.core.models import User

with connection.cursor() as c:
    c.execute("select to_regclass('firn.person') is not null and to_regclass('firn.declared_group') is not null")
    owned = c.fetchone()[0]
    if owned and os.environ["OBJECT_KIND"] == "users":
        user = User.objects.filter(pk=int(os.environ["OBJECT_PK"])).first()
        c.execute(
            "select count(*) > 0 from firn.person where state = 'managed' and user_uuid = %s",
            [str(user.uuid) if user else None],
        )
        owned = c.fetchone()[0]
    elif owned:
        c.execute("select count(*) > 0 from firn.declared_group where group_uuid = %s::uuid", [os.environ["OBJECT_PK"]])
        owned = c.fetchone()[0]
print("OWNED", "yes" if owned else "no")
