import unittest
from token_bucket import TokenBucket
from middleware import RateLimitMiddleware


class TestRateLimiter(unittest.TestCase):
    def test_refill_clamped_to_capacity(self):
        bucket = TokenBucket(capacity=5.0, refill_rate_per_sec=2.0)
        ok, _ = bucket.allow(now=100.0, cost=1.0)
        self.assertTrue(ok)
        self.assertLessEqual(bucket.tokens, 5.0)

    def test_negative_cost_rejected(self):
        bucket = TokenBucket(capacity=5.0, refill_rate_per_sec=1.0)
        with self.assertRaises(ValueError):
            bucket.allow(now=1.0, cost=-2.0)

    def test_middleware_sets_retry_after(self):
        bucket = TokenBucket(capacity=1.0, refill_rate_per_sec=0.5)
        mw = RateLimitMiddleware(bucket)
        self.assertEqual(mw.handle_request(now=0.0, cost=1.0)["status"], 200)
        denied = mw.handle_request(now=0.0, cost=1.0)
        self.assertEqual(denied["status"], 429)
        self.assertIn("Retry-After", denied["headers"])
        self.assertEqual(denied["headers"]["Retry-After"], "2.0")


if __name__ == "__main__":
    unittest.main()
