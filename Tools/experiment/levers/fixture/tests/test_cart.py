import unittest

from shop.cart import Cart
from shop.money import fmt, to_cents


class MoneyTests(unittest.TestCase):
    def test_to_cents(self):
        self.assertEqual(to_cents("12.34"), 1234)
        self.assertEqual(to_cents("0.5"), 50)
        self.assertEqual(to_cents("7"), 700)

    def test_fmt(self):
        self.assertEqual(fmt(1234), "12.34")
        self.assertEqual(fmt(5), "0.05")


class CartTests(unittest.TestCase):
    def test_simple(self):
        c = Cart(); c.add("bread", 2)
        self.assertEqual(c.total(), 450)

    def test_bulk_three_items(self):
        c = Cart(); c.add("apple", 3)
        self.assertEqual(c.subtotal(), 135)

    def test_tax_on_wine(self):
        c = Cart(); c.add("wine")
        self.assertEqual(c.total(), 1440)

    def test_coupon(self):
        c = Cart(); c.add("wine", 2)
        self.assertEqual(c.total("SAVE5"), 2380)


if __name__ == "__main__":
    unittest.main()
