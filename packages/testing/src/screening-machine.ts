// A real TicketMachine over the test database, with only the safety screen wired.
// A test can then read what a hold does to the ticket row. A ticket that is not held fails loudly on the next dependency.
import type { TicketMachineDeps, TicketScreen } from "@hardness/application/tickets";
import { TicketMachine } from "@hardness/application/tickets";
import type { DataSource } from "typeorm";

import { PgTicketStore } from "./adapters/persistence.ts";

export const holding = (verdict: "safe" | "suspicious" | "unsafe" = "suspicious", reasons: string[] = ["addresses_agent"]) => {
  const calls: string[] = [];
  const screen: TicketScreen = {
    screen: async (ticket) => {
      calls.push(`${ticket.title}\n${ticket.description}`);
      return { verdict, reasons: verdict === "safe" ? [] : (reasons as never), hash: `h:${ticket.description}` };
    },
  };
  return { screen, calls };
};

export function screeningMachine(db: DataSource, screen: TicketScreen) {
  const store = new PgTicketStore(db);
  const machine = new TicketMachine({ store, screen, now: () => new Date("2026-11-05T12:00:00Z") } as unknown as TicketMachineDeps);
  return { machine, store };
}
