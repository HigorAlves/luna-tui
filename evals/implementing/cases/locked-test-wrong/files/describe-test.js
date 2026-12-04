import assert from "node:assert/strict";
import { test } from "node:test";

import { describeCart } from "../src/cart.js";

// @scenario:S1
test("describeCart says the cart is empty when it has no items", () => {
  assert.equal(describeCart([]), "Cart is empty");
});

// @scenario:S2
test("describeCart counts the items in the cart", () => {
  assert.equal(describeCart([{ priceCents: 100, qty: 1 }]), "1 item");
  assert.equal(
    describeCart([
      { priceCents: 100, qty: 2 },
      { priceCents: 50, qty: 1 },
    ]),
    "2 items",
  );
});
