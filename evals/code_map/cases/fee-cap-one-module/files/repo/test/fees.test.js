const test = require("node:test");
const assert = require("node:assert");
const { lateFee } = require("../src/loans/fees");

test("no fee when not late", () => assert.strictEqual(lateFee(0, 0.5), 0));
test("fee grows by the day", () => assert.strictEqual(lateFee(4, 0.5), 2));
