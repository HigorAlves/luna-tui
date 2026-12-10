// The breach card (RFC 0008, wave 5): when an assessment finds at least one regime, the incident gets ONE board card, so the clocks are seen
// and triage reads it as P0 (a `security` label on its source). The card's id is kept on the incident, so a reassessment never makes a second.
// Each clock is one `compliance.deadline` event on the card, as the vulnerability job logs an overdue alert.
// The safety screen reads the incident's title. A held title does not stop the card, because legal clocks run. The card then has a title in fixed words,
// carries no text of the incident, and runs untrusted (`untrustedOrigin`).
import { assessedBreach } from "@hardness/domain/compliance";
import type { BreachRegime, Incident } from "@hardness/domain/compliance";
import { messageOf } from "@application/shared/github.ts";
import type { NewTask } from "@application/pipeline/pipeline.ts";

/** Who must be told, per regime. */
const TOLD: Record<BreachRegime, string> = {
  gdpr: "the supervisory authority (GDPR Art. 33), and the people affected when the risk to them is high",
  lgpd: "the ANPD and the people affected (LGPD)",
  hipaa: "the people affected, and HHS (HIPAA breach notification)",
  us_privacy: "the people affected, and the state attorneys general where a state law asks (US state breach laws)",
};

export interface BreachCardDeps {
  pipeline: { createTask(input: NewTask): Promise<{ id: string }>; record(id: string, kind: string, payload: Record<string, unknown>): Promise<void> };
  /** Keeps the card id on the stored incident. */
  update(id: string, patch: { breachCardId: string }): Promise<Incident | null>;
  /**
   * The safety screen on text. The wiring hands this function, so this feature imports nothing of the tickets feature.
   * A screen that throws counts as a hold. Without it, nothing is screened.
   */
  screen?: (text: { key: string; title: string; description: string }) => Promise<{ verdict: "safe" | "suspicious" | "unsafe" }>;
  log?: (line: string) => void;
}

/** Given an incident with its fresh assessment, makes the card when there is none yet and a regime applies; returns the incident as stored. */
export function breachCards(deps: BreachCardDeps): (incident: Incident) => Promise<Incident> {
  const log = deps.log ?? ((line: string) => console.warn(line));
  return async (incident) => {
    const breach = assessedBreach(incident.breach);
    if (incident.breachCardId || !breach || breach.regimes.length === 0) return incident;
    try {
      const clocks = breach.clocks as Record<string, string>;
      const held = await holds(deps, incident);
      if (held) log(`incidents: ${incident.id}: the title is held by the safety screen: the card has a title in fixed words`);
      const task = await deps.pipeline.createTask({
        title: held ? `Breach notification: incident ${incident.id}` : `Breach notification: ${incident.title}`,
        description: [
          held
            ? `A breach assessment of the incident ${incident.id} (${incident.severity}) found notification duties.`
            : `A breach assessment of the incident "${incident.title}" (${incident.severity}${incident.service ? `, service ${incident.service}` : ""}) found notification duties.`,
          "",
          "Deadlines, from when the company became aware of it:",
          ...breach.regimes.map((regime) => `- ${regime}: by ${clocks[regime] ?? "unknown"}. Tell ${TOLD[regime]}.`),
        ].join("\n"),
        repoPath: null,
        // A `security` label on the source knocks the card's priority out to P0 when triage reads its signals.
        source: { kind: "incident", id: incident.id, labels: ["security"], ...(held ? { untrustedOrigin: true } : {}) },
        originMachine: "automation",
        hints: { kind: "security", urgency: "critical" },
        // A Jira key in the incident's title names the incident's own ticket: linking it would let the Jira sync move that ticket.
        noJiraDetection: true,
      });
      for (const regime of breach.regimes) {
        await deps.pipeline.record(task.id, "compliance.deadline", { incident: incident.id, regime, deadline: clocks[regime] ?? null }).catch((error: unknown) => log(`incidents: ${incident.id} ${regime}: ${messageOf(error)}`));
      }
      return (await deps.update(incident.id, { breachCardId: task.id })) ?? { ...incident, breachCardId: task.id };
    } catch (error) {
      log(`incidents: breach card for ${incident.id}: ${messageOf(error)}`);
      return incident;
    }
  };
}

/** True when the safety screen holds the incident's title and service. A screen that throws holds it as well. */
async function holds(deps: BreachCardDeps, incident: Incident): Promise<boolean> {
  if (!deps.screen) return false;
  try {
    return (await deps.screen({ key: `incident:${incident.id}`, title: incident.title, description: incident.service ?? "" })).verdict !== "safe";
  } catch {
    return true;
  }
}
