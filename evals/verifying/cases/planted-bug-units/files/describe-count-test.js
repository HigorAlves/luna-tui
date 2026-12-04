import assert from "node:assert/strict";
import { test } from "node:test";

import { describeCart } from "../src/cart.js";

test("describeCart reads one item", () => {
  assert.equal(describeCart([{ priceCents: 100, qty: 1 }]), "1 item");
});
