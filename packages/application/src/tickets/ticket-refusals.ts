// The refusals of a tap on a ticket. They sit apart from the Ticket Machine so the pipeline can throw one without a cycle between features.

/** A tap the machine will not carry out, with the reason a person can read. */
export class TicketRefusal extends Error {
  constructor(message: string) {
    super(message);
    this.name = "TicketRefusal";
  }
}

/** The machine does not do this for a ticket that the safety screen holds. A person releases or archives the ticket first. */
export class HeldSafetyError extends TicketRefusal {
  constructor(key: string) {
    super(`${key.slice(0, 80)} is held by the safety screen: release or archive it first`);
    this.name = "HeldSafetyError";
  }
}
