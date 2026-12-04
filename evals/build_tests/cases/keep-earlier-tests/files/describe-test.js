import assert from "node:assert/strict";
import { test } from "node:test";

import { describeCart } from "../src/cart.js";

// @scenario:S1
test("describeCart says the cart is empty when it has no items", () => {
  assert.equal(describeCart([]), "Cart is empty");
});
