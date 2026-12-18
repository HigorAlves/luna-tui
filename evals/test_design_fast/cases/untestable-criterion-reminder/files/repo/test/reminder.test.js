const test = require("node:test");
const assert = require("node:assert");
const { formatReminder } = require("../src/notify/reminder");

test("names the book", () => assert.match(formatReminder({ title: "Dune" }), /Dune/));
