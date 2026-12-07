from pricing import compute_subtotal


def build_invoice(items: list[dict], tax_rate: float = 0.07) -> dict:
    subtotal = 0.0
    taxable_subtotal = 0.0
    for item in items:
        line = compute_subtotal(
            unit_price=item["unit_price"],
            quantity=item["quantity"],
            discount_pct=item.get("discount_pct", 0.0),
        )
        subtotal += line
        taxable_subtotal += line
    tax = round(taxable_subtotal * tax_rate, 2)
    return {
        "subtotal": round(subtotal, 2),
        "tax": tax,
        "total": round(subtotal + tax, 2),
    }
