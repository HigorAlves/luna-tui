const test = require("node:test");
const assert = require("node:assert");
const { normaliseName } = require("../src/members/members");

test("trims and collapses spaces", () => assert.strictEqual(normaliseName("  Ana   Reis "), "Ana Reis"));
