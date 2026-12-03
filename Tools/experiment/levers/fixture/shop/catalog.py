from .money import to_cents

PRICES = {
    "apple": to_cents("0.5"),
    "bread": to_cents("2.25"),
    "cheese": to_cents("7.9"),
    "wine": to_cents("12"),
}

TAXED = {"wine", "cheese"}


def price(sku: str) -> int:
    return PRICES[sku]
