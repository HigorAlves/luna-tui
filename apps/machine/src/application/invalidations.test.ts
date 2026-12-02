// Every `*.changed` message of the contract has its call, and each passes the stream's schema.
import { type StreamMessage, areaOf } from "@hardness/contracts";
import { expect, it } from "vitest";

import { StreamMessageSchema } from "../adapters/http/routes/events.openapi.ts";
import { invalidations } from "./invalidations.ts";

it("says each invalidation as the stream's schema has it, and each belongs to an area", () => {
  const said: StreamMessage[] = [];
  const changed = invalidations({ publish: (m) => said.push(m) });
  changed.inbox(); changed.notices(); changed.floor(); changed.backlog(); changed.tickets(); changed.compliance(); changed.economy(); changed.repos();
  changed.jira("https://acme.atlassian.net"); changed.slack("T1"); changed.settings("jira", 3); changed.credentials("c1"); changed.budgets("day", "today"); changed.job("j1", "done");
  expect(said).toHaveLength(14);
  expect(new Set(said.map((m) => m.type)).size).toBe(14);
  for (const message of said) {
    expect(StreamMessageSchema.parse(message)).toEqual(message);
    expect(areaOf(message.type)).not.toBeNull();
  }
});
