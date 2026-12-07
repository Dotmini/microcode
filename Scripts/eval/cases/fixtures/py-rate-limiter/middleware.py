from token_bucket import TokenBucket


class RateLimitMiddleware:
    def __init__(self, bucket: TokenBucket):
        self.bucket = bucket

    def handle_request(self, now: float, cost: float = 1.0) -> dict:
        allowed, retry_after = self.bucket.allow(now=now, cost=cost)
        if allowed:
            return {"status": 200, "headers": {}}
        # Bug 3: omits Retry-After header when rate-limited
        return {"status": 429, "headers": {}}
