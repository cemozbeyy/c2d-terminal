from .catalog import TAXED, price
from .discounts import bulk, coupon

TAX_RATE_PERCENT = 20


class Cart:
    def __init__(self):
        self.lines = {}

    def add(self, sku: str, qty: int = 1) -> None:
        self.lines[sku] = self.lines.get(sku, 0) + qty

    def subtotal(self) -> int:
        total = 0
        for sku, qty in self.lines.items():
            unit = price(sku)
            total += unit * qty - bulk(sku, qty, unit)
        return total

    def tax(self) -> int:
        taxed = sum(price(s) * q - bulk(s, q, price(s)) for s, q in self.lines.items() if s in TAXED)
        return taxed * TAX_RATE_PERCENT // 100

    def total(self, code=None) -> int:
        sub = self.subtotal()
        return sub + self.tax() - coupon(sub, code)
