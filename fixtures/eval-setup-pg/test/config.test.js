import assert from "node:assert/strict";
import { test } from "node:test";

import { databaseConfig } from "../src/config.js";

test("DATABASE_URL names a postgres database", () => {
  const config = databaseConfig();
  assert.ok(config.host, "DATABASE_URL has a host");
  assert.equal(config.port, 5432);
  assert.equal(config.database, "app");
});
