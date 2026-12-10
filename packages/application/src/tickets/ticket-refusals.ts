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
  /** `message` is for a source that has no ticket row to release, such as a Slack message. It is fixed words and never model text. */
  constructor(key: string, message?: string) {
    super(message ?? `${key.slice(0, 80)} is held by the safety screen: release or archive it first`);
    this.name = "HeldSafetyError";
  }
}

/** A person tried to release or archive a ticket that the safety screen does not hold. */
export class NotHeldError extends TicketRefusal {
  constructor(key: string) {
    super(`${key.slice(0, 80)} is not held by the safety screen: there is nothing to release or archive`);
    this.name = "NotHeldError";
  }
}
