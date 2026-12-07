import os

# Insecure hardcoded fallback secret when JWT_SECRET is unset
JWT_SECRET = os.environ.get("JWT_SECRET", "dev-secret-12345")
ADMIN_ROLES = {"admin", "superadmin"}
