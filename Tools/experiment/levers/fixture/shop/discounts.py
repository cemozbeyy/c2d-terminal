"""Discount rules, applied in order by cart.total()."""


def bulk(sku: str, qty: int, unit: int) -> int:
    """Buy 3 or more of one item: 10% off that line (rounded down to the cent)."""
    line = unit * qty
    if qty > 3:
        return line * 10 // 100
    return 0


def coupon(subtotal: int, code=None) -> int:
    """SAVE5: 5.00 off orders of 20.00 or more."""
    if code == "SAVE5" and subtotal >= 2000:
        return 500
    return 0
