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
  /**
   * `message` is for a source that has no ticket row to release, such as a `POST /runs` call. It is fixed words and never model text.
   * `reason` is a code for a hold that is not the screen's verdict: `site_required` for a Jira key that two sites hold.
   */
  constructor(key: string, message?: string, readonly reason?: "site_required") {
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

/** A person released a ticket with a stale hash. It names neither the text the screen read last nor the text the store holds now. The ticket changed since the person read it. */
export class SafetyChangedError extends TicketRefusal {
  constructor(key: string) {
    super(`${key.slice(0, 80)} changed since you read it: read it again before you release it`);
    this.name = "SafetyChangedError";
  }
}

/** The text of the ticket changed since the screen read it. The machine reads it again, and the tap works once that read is done. */
export class NotScreenedError extends TicketRefusal {
  constructor(key: string) {
    super(`${key.slice(0, 80)} changed since the safety screen read it: the machine reads it again, so try again in a moment`);
    this.name = "NotScreenedError";
  }
}
