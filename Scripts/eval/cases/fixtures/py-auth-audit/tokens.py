import hashlib
import hmac
import json
import base64
from config import JWT_SECRET


def verify_token(token: str) -> dict | None:
    parts = token.split(".")
    if len(parts) != 2:
        return None
    payload_b64, sig = parts
    expected = hmac.new(JWT_SECRET.encode(), payload_b64.encode(), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(sig, expected):
        return None
    payload = json.loads(base64.urlsafe_b64decode(payload_b64 + "=="))
    # Bug: never checks payload["exp"] expiration timestamp!
    return payload
