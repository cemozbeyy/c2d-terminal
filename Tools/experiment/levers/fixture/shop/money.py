"""Money helpers. Amounts are integer cents everywhere."""


def to_cents(amount: str) -> int:
    """'12.34' -> 1234, '5' -> 500, '0.5' -> 50."""
    whole, _, frac = amount.partition(".")
    frac = (frac + "00")[:2]
    return int(whole) * 100 + int(frac)


def fmt(cents: int) -> str:
    return f"{cents // 100}.{cents % 100:02d}"
