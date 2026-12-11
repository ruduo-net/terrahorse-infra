"""Install a temporary AWS session in the dashboard's in-memory filesystem."""

from datetime import datetime, timezone
import json
from pathlib import Path
import sys
import tempfile


SESSION = Path("/run/storefront-logs/aws-session.json")

try:
    credentials = json.load(sys.stdin)
    if type(credentials["Version"]) is not int or credentials["Version"] != 1:
        raise ValueError
    fields = ("AccessKeyId", "SecretAccessKey", "SessionToken", "Expiration")
    session = {key: credentials[key] for key in fields}
    if not all(isinstance(value, str) and value for value in session.values()):
        raise ValueError
    expires = datetime.fromisoformat(session["Expiration"])
    if expires <= datetime.now(timezone.utc):
        raise ValueError
except (KeyError, TypeError, ValueError):
    sys.exit("No valid temporary AWS session was received. Sign in with aws-vault and try again.")

with tempfile.NamedTemporaryFile(mode="w", dir=SESSION.parent, delete=False) as output:
    temporary = Path(output.name)
    try:
        json.dump({"Version": 1, **session}, output)
        output.close()
        temporary.replace(SESSION)
    finally:
        temporary.unlink(missing_ok=True)
