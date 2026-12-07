def compute_subtotal(unit_price: float, quantity: int, discount_pct: float = 0.0) -> float:
    if quantity < 0:
        raise ValueError("quantity must be non-negative")
    gross = unit_price * quantity
    return round(gross * (1.0 - discount_pct / 100.0), 2)
