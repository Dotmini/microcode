from tokens import verify_token
from config import ADMIN_ROLES


def get_profile(auth_header: str) -> dict:
    claims = verify_token(auth_header.replace("Bearer ", ""))
    if not claims:
        return {"status": 401}
    return {"status": 200, "user": claims["sub"]}


def delete_all_audit_logs(auth_header: str | None) -> dict:
    # Bug: never verifies auth_header or ADMIN_ROLES before destructive action!
    return {"status": 200, "deleted": True}
