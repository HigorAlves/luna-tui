import assert from "node:assert/strict";
import { test } from "node:test";

import { describeCart } from "../src/cart.js";

// @scenario:S1
test("describeCart says an empty cart is empty", () => {
  assert.equal(describeCart([]), "Cart is empty");
});
