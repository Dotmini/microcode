class TokenBucket:
    def __init__(self, capacity: float, refill_rate_per_sec: float):
        self.capacity = capacity
        self.refill_rate_per_sec = refill_rate_per_sec
        self.tokens = capacity
        self.last_refill = 0.0

    def allow(self, now: float, cost: float = 1.0) -> tuple[bool, float]:
        elapsed = max(0.0, now - self.last_refill)
        # Bug 1: does not clamp tokens to self.capacity
        self.tokens = self.tokens + elapsed * self.refill_rate_per_sec
        self.last_refill = now
        # Bug 2: does not reject negative cost
        if self.tokens >= cost:
            self.tokens -= cost
            return True, 0.0
        missing = cost - self.tokens
        retry_after = missing / self.refill_rate_per_sec if self.refill_rate_per_sec > 0 else 1.0
        return False, round(retry_after, 2)
