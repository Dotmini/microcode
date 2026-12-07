import unittest
from pricing import compute_subtotal
from invoice import build_invoice
from formatter import format_invoice_summary


class TestInvoiceService(unittest.TestCase):
    def test_subtotal_with_discount(self):
        self.assertEqual(compute_subtotal(100.0, 2, discount_pct=10.0), 180.0)

    def test_invoice_totals(self):
        items = [
            {"unit_price": 100.0, "quantity": 2},
            {"unit_price": 50.0, "quantity": 1},
        ]
        inv = build_invoice(items, tax_rate=0.07)
        self.assertEqual(inv["subtotal"], 250.0)
        self.assertEqual(inv["tax"], 17.5)
        self.assertEqual(inv["total"], 267.5)

    def test_formatter(self):
        text = format_invoice_summary([{"unit_price": 100.0, "quantity": 1}], tax_rate=0.07)
        self.assertIn("Total: 107.00", text)


if __name__ == "__main__":
    unittest.main()
