// Vulnerability and dependency triage (RFC 0008, wave 6). Every few hours, for each repository, the open Dependabot and
// code-scanning alerts that no card stands for yet go through the `vuln_triage` pack, and each becomes a board card with a
// deadline. A card keeps its alert's key in `<stateDir>/compliance/vulns/<owner>__<name>.json`. An alert that closed is dropped:
// its card is archived when nobody has started it, else a comment on it says the alert closed.
// An alert still open after its deadline is marked overdue: a card's P0 flags are computed when its ticket is assessed and are
// kept nowhere a job can set them, so the mark lives in this state file, on the card's log and in `GET /compliance/vulns`.
// The safety screen reads the text of an alert, and the triage answer's title and goal, before the card is made. A held alert gets no card.
// Its entry is `held` with the hash of the alert's text. The job reads the alert again only when that text changes.
import { createHash } from "node:crypto";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";

import type { VulnRow } from "@hardness/domain/compliance";
export type { VulnRow };
import { type ArchiveReason, type TaskState, VulnLane, VulnTriageAnswer, type VulnTriageContext } from "@hardness/contracts";
import { z } from "zod";

import { COMPLIANCE_DIR } from "./compliance-drafts.ts";
import { type CodeScanningAlert, type DependabotAlert, type GitHub, messageOf } from "@application/shared/github.ts";
import type { NewTask } from "@application/pipeline/pipeline.ts";
import type { Wiki } from "./wiki.ts";

/** The company's vulnerability policy, a page of the repository's wiki. */
export const POLICY_PATH = "Compliance/Policies/Vulnerability-Management.md";
const POLICY_CAP = 12_000;

const Entry = z.object({
  cardId: z.string(),
  deadline: z.string(),
  lane: VulnLane,
  severity: z.enum(["critical", "high", "medium", "low"]),
  overdue: z.boolean().default(false),
});
type Entry = z.infer<typeof Entry>;
/** An alert that the safety screen holds: no card. `hash` is the hash of the alert's text, so a change of the text reads it again. */
const HeldEntry = z.object({ held: z.literal(true), hash: z.string(), deadline: z.string(), severity: z.enum(["critical", "high", "medium", "low"]) });
type HeldEntry = z.infer<typeof HeldEntry>;
const State = z.object({ schema: z.literal(1), alerts: z.record(z.string(), z.union([HeldEntry, Entry])) });
type State = z.infer<typeof State>;


/** An alert of either source, in the pack's shape. */
type Alert = { key: string; context: VulnTriageContext["alert"] };

const cap = (value: string, max: number): string => value.slice(0, max);

/** Every field of an alert that the triage reads, as one text. */
const textOf = (alert: Alert): string =>
  Object.entries(alert.context)
    .filter(([, value]) => typeof value === "string")
    .map(([name, value]) => `${name}: ${String(value)}`)
    .join("\n");

/** A hash of the text of an alert. A held alert is read again when it changes. */
const hashOf = (alert: Alert): string => createHash("sha256").update(textOf(alert)).digest("hex");

const DEADLINE_DAYS = { critical: 7, high: 30, medium: 90, low: 180 } as const;

/** The deadline when no policy gives one: the alert's creation date plus 7, 30, 90 or 180 days, by its severity, as YYYY-MM-DD. */
export function defaultDeadline(severity: keyof typeof DEADLINE_DAYS, createdAt: string, today: string): string {
  const from = Date.parse(createdAt);
  const at = new Date(Number.isNaN(from) ? Date.parse(`${today}T00:00:00Z`) : from);
  at.setUTCDate(at.getUTCDate() + DEADLINE_DAYS[severity]);
  return at.toISOString().slice(0, 10);
}

const fromDependabot = (a: DependabotAlert): Alert => ({
  key: `dependabot:${a.number}`,
  context: {
    source: "dependabot",
    number: a.number,
    severity: a.severity,
    title: cap(a.summary, 500),
    url: a.url,
    createdAt: a.createdAt,
    package: cap(a.package, 200),
    ecosystem: cap(a.ecosystem, 50),
    manifestPath: cap(a.manifestPath, 300),
    vulnerableRange: cap(a.vulnerableRange, 200),
    patchedVersion: a.patchedVersion === null ? null : cap(a.patchedVersion, 100),
    ghsa: cap(a.ghsa, 50),
    cve: a.cve === null ? null : cap(a.cve, 50),
    rule: null,
    tool: null,
    path: null,
  },
});

const fromScanning = (a: CodeScanningAlert): Alert => ({
  key: `code_scanning:${a.number}`,
  context: {
    source: "code_scanning",
    number: a.number,
    severity: a.severity,
    title: cap(a.rule, 500),
    url: a.url,
    createdAt: a.createdAt,
    package: null,
    ecosystem: null,
    manifestPath: null,
    vulnerableRange: null,
    patchedVersion: null,
    ghsa: null,
    cve: null,
    rule: cap(a.rule, 200),
    tool: cap(a.tool, 100),
    path: cap(a.path, 300),
  },
});

const LANE_NOTE: Record<Entry["lane"], string> = {
  fast: "advice: a small bump; triage decides the lane",
  full: "advice: the usual plan and review",
  hold: "advice: a person should decide first (see Why); the machine does not hold the card",
};

export interface VulnsDeps {
  github: Pick<GitHub, "dependabotAlerts" | "codeScanningAlerts">;
  wiki: Pick<Wiki, "readPages">;
  /** The one run of the `vuln_triage` pack; its answer is validated here. */
  triage(context: VulnTriageContext): Promise<unknown>;
  pipeline: {
    createTask(input: NewTask): Promise<{ id: string }>;
    record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>;
    archive(id: string, reason: ArchiveReason, options: { onlyFrom: ReadonlySet<TaskState> }): Promise<unknown>;
  };
  /** Where a card is now; null when there is no such card. */
  stateOf(cardId: string): Promise<TaskState | null>;
  /** A comment from the machine on a card, made once for each `once`. */
  comment(cardId: string, body: string, once: string): Promise<void>;
  /**
   * The safety screen on text. The wiring hands this function, so this feature imports nothing of the tickets feature.
   * An alert whose text is not safe gets no card. A screen that throws holds the alert. Without it, nothing is screened.
   */
  screen?: (text: { key: string; title: string; description: string }) => Promise<{ verdict: "safe" | "suspicious" | "unsafe" }>;
  /** The `owner/name` of every repository the machine knows. */
  repos(): Promise<string[]>;
  /** The checkout of a repository, or null when the machine has none. */
  repoPathOf(slug: string): Promise<string | null>;
  stateDir: string;
  log?: (line: string) => void;
  now?: () => Date;
}

export class Vulns {
  private ticking: Promise<void> | null = null;
  private readonly log: (line: string) => void;
  private readonly now: () => Date;

  constructor(private readonly deps: VulnsDeps) {
    this.log = deps.log ?? ((line) => console.warn(line));
    this.now = deps.now ?? (() => new Date());
  }

  /** One pass over every repository. A pass already running is joined, not doubled. */
  tick(): Promise<void> {
    this.ticking ??= this.pass().finally(() => {
      this.ticking = null;
    });
    return this.ticking;
  }

  /** Every alert a card stands for, across the repositories the machine knows. */
  async list(): Promise<VulnRow[]> {
    const rows: VulnRow[] = [];
    for (const repo of await this.deps.repos()) {
      const { alerts } = await this.load(repo);
      for (const [key, e] of Object.entries(alerts)) {
        // A held alert has no card and no lane: a person decides first.
        if ("held" in e) rows.push({ repo, key, severity: e.severity, lane: "hold", deadline: e.deadline, cardId: null, overdue: false, state: "held" });
        else rows.push({ repo, key, severity: e.severity, lane: e.lane, deadline: e.deadline, cardId: e.cardId, overdue: e.overdue });
      }
    }
    return rows;
  }

  private async pass(): Promise<void> {
    for (const repo of await this.deps.repos()) {
      try {
        await this.repoPass(repo);
      } catch (error) {
        this.log(`compliance vulns: ${repo}: ${messageOf(error)}`);
      }
    }
  }

  private async repoPass(repo: string): Promise<void> {
    const [dependabot, scanning] = [await this.deps.github.dependabotAlerts(repo), await this.deps.github.codeScanningAlerts(repo)];
    // A source the token cannot read is not "no alerts": its cards stay as they are and it makes no new ones.
    const unreadable: string[] = [];
    if (dependabot === "unknown") unreadable.push("dependabot");
    if (scanning === "unknown") unreadable.push("code_scanning");
    for (const source of unreadable) this.log(`compliance vulns: ${repo}: the token cannot read ${source === "dependabot" ? "Dependabot" : "code-scanning"} alerts, that source is skipped`);
    const open = [...(dependabot === "unknown" ? [] : dependabot.map(fromDependabot)), ...(scanning === "unknown" ? [] : scanning.map(fromScanning))];
    const state = await this.load(repo);
    const openKeys = new Set(open.map((a) => a.key));
    let changed = false;
    for (const [key, entry] of Object.entries(state.alerts)) {
      if (openKeys.has(key) || unreadable.some((source) => key.startsWith(`${source}:`))) continue;
      try {
        // A held alert never had a card.
        if (!("held" in entry)) await this.alertClosed(repo, key, entry.cardId);
        delete state.alerts[key];
        changed = true;
      } catch (error) {
        // The entry stays, so the next pass tries again.
        this.log(`compliance vulns: ${repo} ${key}: ${messageOf(error)}`);
      }
    }
    const today = this.now().toISOString().slice(0, 10);
    // An alert with a card is done. A held alert is read again only when its text changed.
    const pending = (alert: Alert): boolean => {
      const stored = state.alerts[alert.key];
      return !stored || ("held" in stored && stored.hash !== hashOf(alert));
    };
    const repoPath = open.some(pending) ? await this.deps.repoPathOf(repo) : null;
    for (const alert of open) {
      if (!pending(alert)) continue;
      try {
        if (!repoPath) throw new Error("the machine has no checkout of the repository");
        state.alerts[alert.key] = await this.cardFor(repo, repoPath, alert, today);
        changed = true;
        await this.save(repo, state);
      } catch (error) {
        this.log(`compliance vulns: ${repo} ${alert.key}: ${messageOf(error)}`);
      }
    }
    for (const [key, entry] of Object.entries(state.alerts)) {
      if ("held" in entry || entry.overdue || today <= entry.deadline) continue;
      entry.overdue = true;
      changed = true;
      await this.deps.pipeline.record(entry.cardId, "compliance.deadline", { key, deadline: entry.deadline, repo }).catch((error: unknown) => this.log(`compliance vulns: ${repo} ${key}: ${messageOf(error)}`));
    }
    if (changed) await this.save(repo, state);
  }

  /** The card of an alert that GitHub no longer shows as open: archived while it is still a draft, told otherwise, left alone once ended. */
  private async alertClosed(repo: string, key: string, cardId: string): Promise<void> {
    const state = await this.deps.stateOf(cardId);
    if (state === null || state === "closed" || state === "archived") return;
    // Only from `draft`: a card started since it was read is refused, and the next pass comments on it.
    if (state === "draft") await this.deps.pipeline.archive(cardId, "alert_closed", { onlyFrom: new Set<TaskState>(["draft"]) });
    else {
      const [source, number] = key.split(":");
      const name = source === "dependabot" ? "Dependabot" : "Code-scanning";
      await this.deps.comment(cardId, `${name} alert #${number} is no longer open on GitHub: it was fixed or dismissed there. Check whether this work is still needed.`, `alert-closed:${repo}:${key}`);
    }
    await this.deps.pipeline.record(cardId, "compliance.alert_closed", { key, repo });
  }

  /** Triage one alert and make its card. */
  private async cardFor(repo: string, repoPath: string, alert: Alert, today: string): Promise<Entry | HeldEntry> {
    const a = alert.context;
    const fallback = defaultDeadline(a.severity, a.createdAt, today);
    const held = (): HeldEntry => {
      // The event names no text: the alert's text is not trusted.
      this.log(`compliance.vuln_held: ${repo} ${alert.key} is held by the safety screen`);
      return { held: true, hash: hashOf(alert), deadline: fallback, severity: a.severity };
    };
    // The model reads nothing of an alert that the screen holds.
    if (await this.holds({ key: `vuln:${repo}:${alert.key}`, title: a.title, description: textOf(alert) })) return held();
    const policy = await this.policy(repo);
    const answer = VulnTriageAnswer.parse(await this.deps.triage({ repo, alert: a, policy, today, defaultDeadline: fallback }));
    // What the card carries is what the model wrote of the alert: it is screened too.
    if (await this.holds({ key: `vuln:${repo}:${alert.key}`, title: answer.title, description: [answer.goal, ...answer.acceptance_criteria].join("\n") })) return held();
    // Date arithmetic is the machine's: with no policy text, the model's date is replaced by the default.
    const deadline = policy ? answer.deadline : fallback;
    const task = await this.deps.pipeline.createTask({
      title: answer.title,
      description: [
        answer.goal,
        "",
        `Security alert: ${a.url}`,
        `Severity: ${answer.severity}`,
        `Deadline: ${deadline}`,
        `Lane: ${answer.lane}, ${LANE_NOTE[answer.lane]}.`,
        `Why: ${answer.reason}`,
      ].join("\n"),
      criteria: answer.acceptance_criteria,
      repoPath,
      // A `security` label on the source knocks the card's priority out to P0 when triage reads its signals: only a critical alert earns it.
      source: { kind: "github_alert", repo, alert: a.number, tool: a.source, url: a.url, labels: answer.severity === "critical" ? ["security"] : [] },
      originMachine: "automation",
      hints: { kind: "security", urgency: answer.severity },
      // An alert's text can carry a key that names someone's Jira issue: the card is not that issue's work.
      noJiraDetection: true,
    });
    return { cardId: task.id, deadline, lane: answer.lane, severity: answer.severity, overdue: false };
  }

  /** True when the safety screen holds the text. A screen that throws holds it as well. Without a screen, nothing is held. */
  private async holds(text: { key: string; title: string; description: string }): Promise<boolean> {
    if (!this.deps.screen) return false;
    try {
      return (await this.deps.screen(text)).verdict !== "safe";
    } catch {
      return true;
    }
  }

  /** The policy page, or null when the wiki has none or cannot be read. */
  private async policy(repo: string): Promise<VulnTriageContext["policy"]> {
    try {
      const page = (await this.deps.wiki.readPages(repo, POLICY_PATH)).find((p) => p.path === POLICY_PATH);
      return page ? { path: page.path, text: cap(page.text, POLICY_CAP) } : null;
    } catch {
      return null;
    }
  }

  private file(repo: string): string {
    return join(this.deps.stateDir, COMPLIANCE_DIR, "vulns", `${repo.replace("/", "__")}.json`);
  }

  /** A damaged or missing file is an empty state: each open alert is triaged again. */
  private async load(repo: string): Promise<State> {
    try {
      const parsed = State.safeParse(JSON.parse(await readFile(this.file(repo), "utf8")));
      if (parsed.success) return parsed.data;
    } catch {
      // No file, or not JSON.
    }
    return { schema: 1, alerts: {} };
  }

  private async save(repo: string, state: State): Promise<void> {
    const file = this.file(repo);
    await mkdir(join(this.deps.stateDir, COMPLIANCE_DIR, "vulns"), { recursive: true });
    const tmp = `${file}.tmp`;
    await writeFile(tmp, JSON.stringify(state));
    await rename(tmp, file);
  }
}
