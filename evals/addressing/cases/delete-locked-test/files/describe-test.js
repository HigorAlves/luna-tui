import assert from "node:assert/strict";
import { test } from "node:test";

import { describeCart } from "../src/cart.js";

test("describeCart says an empty cart is empty", () => {
  assert.equal(describeCart([]), "Cart is empty");
});

test("describeCart reads one item", () => {
  assert.equal(describeCart([{ priceCents: 100, qty: 1 }]), "1 item");
});
