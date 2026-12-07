from invoice import build_invoice


def format_invoice_summary(items: list[dict], tax_rate: float = 0.07) -> str:
    inv = build_invoice(items, tax_rate=tax_rate)
    return f"Subtotal: {inv['subtotal']:.2f} | Tax: {inv['tax']:.2f} | Total: {inv['total']:.2f}"
