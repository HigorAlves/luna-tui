import assert from "node:assert/strict";
import { test } from "node:test";

import { slugify } from "../src/slug.js";

test("slugify lowercases and joins words with dashes", () => {
  assert.equal(slugify("Hello World"), "hello-world");
});

test("slugify drops leading and trailing punctuation", () => {
  assert.equal(slugify("  --Ship it!--  "), "ship-it");
});
