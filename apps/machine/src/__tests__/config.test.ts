import { chmodSync, existsSync, mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { DEFAULT_MACHINE_POLICY } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import {
  DEFAULT_DATABASE_URL,
  DEFAULT_GUARD_JUDGE_PORT,
  DEFAULT_MAX_CONCURRENT_TASKS,
  DEFAULT_PORT,
  DEFAULT_RETENTION_DAYS,
  loadConfig,
  sandboxPolicyNotes,
  tracesConfig,
} from "../config.ts";

describe("loadConfig", () => {
  it("uses the dev defaults", () => {
    expect(loadConfig({ HOME: "/home/me" })).toEqual({
      databaseUrl: DEFAULT_DATABASE_URL,
      port: DEFAULT_PORT,
      host: "127.0.0.1",
      publicPort: null,
      apiToken: null,
      agents: true,
      egress: { enabled: true, engineHosts: [], relay: true },
      maxConcurrentTasks: DEFAULT_MAX_CONCURRENT_TASKS,
      runSlots: 1,
      runnerImage: "hardness-runner:dev",
      runnerQaImage: "hardness-runner-qa:dev",
      runnerVideoImage: "hardness-runner-video:dev",
      runnerGuardImage: "hardness-runner-guard:dev",
      guardJudgePort: DEFAULT_GUARD_JUDGE_PORT,
      worktreesDir: "/home/me/Developer/worktrees",
      stateDir: "/home/me/.local/state/hardness",
      credentialsDir: "/home/me/.local/state/hardness/credentials",
      version: "dev",
      githubPoll: { repos: [], intervalMs: 300_000, label: "ready-for-agent" },
      githubPrs: { enabled: true, intervalMs: 60_000, allIntervalMs: 900_000 },
      shipPoll: { intervalMs: null },
      githubToken: null,
      graphIntervalSecs: 600,
      retentionDays: DEFAULT_RETENTION_DAYS,
      taskBudgetUsd: null,
      dailyBudgetUsd: null,
      disabledRuntimes: [],
      engineBudgets: {},
      restartPolicy: "requeue",
      traces: { mode: "off" },
      worktreeRetentionDays: 1,
      maxPerRepo: null,
      maxPerStage: {},
      repoMap: {},
      reposDir: "/home/me/Developer",
      threadReplies: true,
      publicUrl: null,
      groundTruth: true,
      economy: true,
      complianceEvidence: true,
      accessReview: true,
      vulnTriage: true,
      managerWikiRepo: null,
      statusReport: { enabled: false, slackChannel: null, day: "monday" },
      incidents: { enabled: true, slackChannel: null, jiraJql: "issuetype = Incident AND updated >= -1d", jiraProject: null },
      decisions: { enabled: true, retentionDays: 365, maxMb: 4096 },
      slack: null,
      slackInbox: { enabled: true, userToken: null, appToken: null, intervalMs: 60_000, markRead: false, rulesPath: expect.stringMatching(/\/\.local\/state\/hardness\/slack-triage\.md$/) as string, digestAt: null, scope: "opted_in" },
      jira: null,
      jiraEnabled: true,
      sentry: null,
      datadog: { apiKey: "", appKey: "", site: "datadoghq.com", scope: "" },
      sla: { gateSecs: 172_800, cycleSecs: null },
      sandboxPolicy: DEFAULT_MACHINE_POLICY,
      mcp: { servers: [], untrusted: "deny" },
    });
  });

  it("reads the port the host publishes the API on, for the docs page's calls (MACHINE_PUBLIC_PORT)", () => {
    expect(loadConfig({ HOME: "/h" }).publicPort).toBeNull();
    expect(loadConfig({ HOME: "/h", MACHINE_PUBLIC_PORT: "4318" }).publicPort).toBe(4318);
    expect(() => loadConfig({ HOME: "/h", MACHINE_PUBLIC_PORT: "http" })).toThrow(/MACHINE_PUBLIC_PORT/);
  });

  it("reads where credentials are kept, and what the build is called", () => {
    expect(loadConfig({ HOME: "/h", MACHINE_STATE_DIR: "/var/hardness" }).credentialsDir).toBe("/var/hardness/credentials");
    expect(loadConfig({ HOME: "/h", MACHINE_CREDENTIALS_DIR: "/var/lib/luna/credentials" }).credentialsDir).toBe("/var/lib/luna/credentials");
    expect(() => loadConfig({ HOME: "/h", MACHINE_CREDENTIALS_DIR: "credentials" })).toThrow(/MACHINE_CREDENTIALS_DIR/);
    expect(loadConfig({ HOME: "/h", LUNA_VERSION: "v2.1.0-14-g70c48ac0" }).version).toBe("v2.1.0-14-g70c48ac0");
    expect(loadConfig({ HOME: "/h", LUNA_VERSION: "a b" }).version).toBe("dev");
  });

  it("takes an empty variable as an unset one: compose passes each that way", () => {
    expect(loadConfig({ HOME: "/h", MACHINE_RETENTION_DAYS: "", MACHINE_GITHUB_PRS_INTERVAL: " ", MACHINE_SHIP_POLL_INTERVAL: "" })).toEqual(loadConfig({ HOME: "/h" }));
  });

  it("reads the guard judge's port: 4319 by default, a custom one, and refuses one that is not a port", () => {
    expect(loadConfig({ HOME: "/h", MACHINE_GUARD_JUDGE_PORT: "4400" }).guardJudgePort).toBe(4400);
    expect(() => loadConfig({ HOME: "/h", MACHINE_GUARD_JUDGE_PORT: "abc" })).toThrow(/MACHINE_GUARD_JUDGE_PORT/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_GUARD_JUDGE_PORT: "70000" })).toThrow(/MACHINE_GUARD_JUDGE_PORT/);
  });

  it("reads the guard image from RUNNER_GUARD_IMAGE", () => {
    expect(loadConfig({ HOME: "/home/me", RUNNER_GUARD_IMAGE: "g:1" }).runnerGuardImage).toBe("g:1");
  });

  it("reads the Slack inbox's tokens and knobs", () => {
    const inbox = loadConfig({
      HOME: "/h",
      MACHINE_SLACK_USER_TOKEN: " xoxp-1 ",
      MACHINE_SLACK_APP_TOKEN: "xapp-1",
      MACHINE_SLACK_INBOX: "off",
      MACHINE_SLACK_INBOX_INTERVAL: "30",
      MACHINE_SLACK_MARK_READ: "on",
      MACHINE_SLACK_RULES: "/state/slack-triage.md",
      MACHINE_SLACK_DIGEST_AT: "08:30",
    }).slackInbox;
    expect(inbox).toEqual({ enabled: false, userToken: "xoxp-1", appToken: "xapp-1", intervalMs: 30_000, markRead: true, rulesPath: "/state/slack-triage.md", digestAt: { hour: 8, minute: 30 }, scope: "opted_in" });
    expect(loadConfig({ HOME: "/h", MACHINE_SLACK_SCOPE: "all" }).slackInbox.scope).toBe("all");
    expect(loadConfig({ HOME: "/h", MACHINE_SLACK_SCOPE: "opted_in" }).slackInbox.scope).toBe("opted_in");
    expect(() => loadConfig({ HOME: "/h", MACHINE_SLACK_SCOPE: "everything" })).toThrow(/MACHINE_SLACK_SCOPE/);
    expect(loadConfig({ HOME: "/h", MACHINE_SLACK_USER_TOKEN: "" }).slackInbox.userToken).toBeNull();
    // The default follows the state dir; a relative path is taken from the repo root.
    expect(loadConfig({ HOME: "/h", MACHINE_STATE_DIR: "/var/hardness" }).slackInbox.rulesPath).toBe("/var/hardness/slack-triage.md");
    expect(loadConfig({ HOME: "/h", MACHINE_SLACK_RULES: "docs/agents/slack-triage.md" }).slackInbox.rulesPath).toMatch(/^\/.*\/docs\/agents\/slack-triage\.md$/);
    // The repo root is found, not counted: the rules file a relative path names is the real one.
    expect(existsSync(loadConfig({ HOME: "/h", MACHINE_SLACK_RULES: "docs/agents/slack-triage.md" }).slackInbox.rulesPath)).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_SLACK_DIGEST_AT: "" }).slackInbox.digestAt).toBeNull();
    expect(() => loadConfig({ HOME: "/h", MACHINE_SLACK_INBOX_INTERVAL: "0" })).toThrow(/MACHINE_SLACK_INBOX_INTERVAL/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_SLACK_DIGEST_AT: "8am" })).toThrow(/MACHINE_SLACK_DIGEST_AT/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_SLACK_DIGEST_AT: "25:00" })).toThrow(/MACHINE_SLACK_DIGEST_AT/);
  });

  it("reads the Datadog keys, which go together, the site and the scope", () => {
    expect(() => loadConfig({ HOME: "/h", MACHINE_DATADOG_API_KEY: "a" })).toThrow(/MACHINE_DATADOG_API_KEY and MACHINE_DATADOG_APP_KEY go together/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_DATADOG_APP_KEY: "b" })).toThrow(/go together/);
    expect(loadConfig({ HOME: "/h", MACHINE_DATADOG_API_KEY: "a", MACHINE_DATADOG_APP_KEY: "b" }).datadog).toEqual({ apiKey: "a", appKey: "b", site: "datadoghq.com", scope: "" });
    expect(loadConfig({ HOME: "/h", MACHINE_DATADOG_SITE: "https://api.datadoghq.eu", MACHINE_DATADOG_SCOPE: " env:prod team:payments " }).datadog).toEqual({ apiKey: "", appKey: "", site: "datadoghq.eu", scope: "env:prod team:payments" });
    for (const [given, site] of [["app.datadoghq.eu", "datadoghq.eu"], ["api.us5.datadoghq.com", "us5.datadoghq.com"], ["https://app.datadoghq.com/", "datadoghq.com"], ["us3.datadoghq.com", "us3.datadoghq.com"]] as const) {
      expect(loadConfig({ HOME: "/h", MACHINE_DATADOG_SITE: given }).datadog.site).toBe(site);
    }
  });

  it("reads Sentry: a token and an org go together, projects and the url are optional", () => {
    expect(loadConfig({ HOME: "/h" }).sentry).toBeNull();
    expect(() => loadConfig({ HOME: "/h", MACHINE_SENTRY_TOKEN: "t" })).toThrow(/MACHINE_SENTRY_TOKEN and MACHINE_SENTRY_ORG go together/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_SENTRY_ORG: "acme" })).toThrow(/go together/);
    expect(loadConfig({ HOME: "/h", MACHINE_SENTRY_TOKEN: " t ", MACHINE_SENTRY_ORG: "acme" }).sentry).toEqual({ token: "t", org: "acme", projects: [], url: "https://sentry.io" });
    expect(loadConfig({ HOME: "/h", MACHINE_SENTRY_TOKEN: "t", MACHINE_SENTRY_ORG: "acme", MACHINE_SENTRY_PROJECTS: " web, api-gateway ,", MACHINE_SENTRY_URL: "https://sentry.acme.internal/" }).sentry).toEqual({
      token: "t",
      org: "acme",
      projects: ["web", "api-gateway"],
      url: "https://sentry.acme.internal",
    });
    expect(() => loadConfig({ HOME: "/h", MACHINE_SENTRY_TOKEN: "t", MACHINE_SENTRY_ORG: "acme/x" })).toThrow(/MACHINE_SENTRY_ORG/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_SENTRY_TOKEN: "t", MACHINE_SENTRY_ORG: "acme", MACHINE_SENTRY_PROJECTS: "web,bad slug" })).toThrow(/MACHINE_SENTRY_PROJECTS/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_SENTRY_TOKEN: "t", MACHINE_SENTRY_ORG: "acme", MACHINE_SENTRY_URL: "http://x" })).toThrow(/MACHINE_SENTRY_URL/);
  });

  it("resolves the state dir by one rule the evals' harvest shares", async () => {
    const { stateDirFrom } = await import("../config.ts");
    expect(stateDirFrom({}, "/h")).toBe("/h/.local/state/hardness");
    expect(stateDirFrom({ MACHINE_STATE_DIR: "/s" }, "/h")).toBe("/s");
    expect(loadConfig({ HOME: "/h", MACHINE_STATE_DIR: "/s" }).stateDir).toBe("/s");
  });

  it("reads the thread-reply switch and the Slack pair, which go together", () => {
    expect(loadConfig({ HOME: "/h", MACHINE_THREAD_REPLIES: "off" }).threadReplies).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_PUBLIC_URL: "https://board.example/" }).publicUrl).toBe("https://board.example");
    for (const bad of ["ftp://x", "javascript:alert(1)", "https://x y", "http://127.0.0.1:4317 ", "not a url", ""]) expect(loadConfig({ HOME: "/h", MACHINE_PUBLIC_URL: bad }).publicUrl, bad).toBeNull();
    expect(loadConfig({ HOME: "/h" }).groundTruth).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_GROUND_TRUTH: "off" }).groundTruth).toBe(false);
    expect(loadConfig({ HOME: "/h" }).economy).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_ECONOMY: "off" }).economy).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_DECISIONS: "off" }).decisions.enabled).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_DECISIONS_RETENTION_DAYS: "7" }).decisions.retentionDays).toBe(7);
    expect(() => loadConfig({ HOME: "/h", MACHINE_DECISIONS_RETENTION_DAYS: "-1" })).toThrow(/MACHINE_DECISIONS_RETENTION_DAYS/);
    // A year by default (it was 90 days), and a size cap of 4 GB; 0 is no limit.
    expect(loadConfig({ HOME: "/h" }).decisions).toEqual({ enabled: true, retentionDays: 365, maxMb: 4096 });
    expect(loadConfig({ HOME: "/h", MACHINE_DECISIONS_RETENTION_DAYS: "0" }).decisions.retentionDays).toBe(0);
    expect(loadConfig({ HOME: "/h", MACHINE_DECISIONS_MAX_MB: "0" }).decisions.maxMb).toBe(0);
    expect(loadConfig({ HOME: "/h", MACHINE_DECISIONS_MAX_MB: "512" }).decisions.maxMb).toBe(512);
    expect(() => loadConfig({ HOME: "/h", MACHINE_DECISIONS_MAX_MB: "-1" })).toThrow(/MACHINE_DECISIONS_MAX_MB must be a non-negative integer/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_DECISIONS_MAX_MB: "big" })).toThrow(/MACHINE_DECISIONS_MAX_MB/);
    expect(loadConfig({ HOME: "/h", MACHINE_SLACK_TOKEN: "xoxb", MACHINE_SLACK_CHANNEL: "C1" }).slack).toEqual({ token: "xoxb", channel: "C1" });
    expect(() => loadConfig({ HOME: "/h", MACHINE_SLACK_TOKEN: "xoxb" })).toThrow(/MACHINE_SLACK_CHANNEL/);
  });

  it("caps the running tasks per repo only when told to", () => {
    expect(loadConfig({ HOME: "/home/me" }).maxPerRepo).toBeNull();
    expect(loadConfig({ HOME: "/home/me", MACHINE_MAX_PER_REPO: "2" }).maxPerRepo).toBe(2);
    expect(() => loadConfig({ MACHINE_MAX_PER_REPO: "0" })).toThrow(/MACHINE_MAX_PER_REPO/);
    expect(() => loadConfig({ MACHINE_MAX_PER_REPO: "two" })).toThrow(/MACHINE_MAX_PER_REPO/);
  });

  it("maps GitHub repos to local paths from MACHINE_REPO_MAP, and scans MACHINE_REPOS_DIR otherwise", () => {
    expect(loadConfig({ HOME: "/home/me" }).repoMap).toEqual({});
    expect(loadConfig({ HOME: "/home/me" }).reposDir).toBe("/home/me/Developer");
    expect(loadConfig({ HOME: "/h", MACHINE_REPO_MAP: "o/a=/r/a, o/b=/r/b", MACHINE_REPOS_DIR: "/r" })).toMatchObject({
      repoMap: { "o/a": "/r/a", "o/b": "/r/b" },
      reposDir: "/r",
    });
    expect(() => loadConfig({ MACHINE_REPO_MAP: "o/a" })).toThrow(/MACHINE_REPO_MAP/);
    expect(() => loadConfig({ MACHINE_REPO_MAP: "oa=/r/a" })).toThrow(/MACHINE_REPO_MAP/);
  });

  it("reads the compliance settings: the monthly evidence job is on unless off, the manager wiki repo is optional and owner/name", () => {
    expect(loadConfig({ HOME: "/h" }).complianceEvidence).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_COMPLIANCE_EVIDENCE: "off" }).complianceEvidence).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_COMPLIANCE_EVIDENCE: "0" }).complianceEvidence).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_COMPLIANCE_EVIDENCE: "1" }).complianceEvidence).toBe(true);
    expect(loadConfig({ HOME: "/h" }).accessReview).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_ACCESS_REVIEW: "off" }).accessReview).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_ACCESS_REVIEW: "0" }).accessReview).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_ACCESS_REVIEW: "1" }).accessReview).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_COMPLIANCE_EVIDENCE: "off" }).accessReview).toBe(true);
    expect(loadConfig({ HOME: "/h" }).vulnTriage).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_VULN_TRIAGE: "off" }).vulnTriage).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_VULN_TRIAGE: "0" }).vulnTriage).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_VULN_TRIAGE: "1" }).vulnTriage).toBe(true);
    expect(loadConfig({ HOME: "/h" }).managerWikiRepo).toBeNull();
    expect(loadConfig({ HOME: "/h", MACHINE_MANAGER_WIKI_REPO: " acme/handbook " }).managerWikiRepo).toBe("acme/handbook");
    expect(() => loadConfig({ HOME: "/h", MACHINE_MANAGER_WIKI_REPO: "nope" })).toThrow(/MACHINE_MANAGER_WIKI_REPO/);
  });

  it("runs the weekly status report only with a home wiki, on Monday by default, off with MACHINE_STATUS_REPORT=off", () => {
    expect(loadConfig({ HOME: "/h" }).statusReport).toEqual({ enabled: false, slackChannel: null, day: "monday" });
    expect(loadConfig({ HOME: "/h", MACHINE_MANAGER_WIKI_REPO: "acme/home" }).statusReport).toEqual({ enabled: true, slackChannel: null, day: "monday" });
    expect(loadConfig({ HOME: "/h", MACHINE_MANAGER_WIKI_REPO: "acme/home", MACHINE_STATUS_REPORT: "off" }).statusReport.enabled).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_MANAGER_WIKI_REPO: "acme/home", MACHINE_STATUS_REPORT: "0" }).statusReport.enabled).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_STATUS_REPORT: "on" }).statusReport.enabled).toBe(false);
    const set = loadConfig({ HOME: "/h", MACHINE_MANAGER_WIKI_REPO: "acme/home", MACHINE_STATUS_SLACK_CHANNEL: " C0123ABC ", MACHINE_STATUS_REPORT_DAY: "Friday" }).statusReport;
    expect(set).toEqual({ enabled: true, slackChannel: "C0123ABC", day: "friday" });
    expect(() => loadConfig({ HOME: "/h", MACHINE_STATUS_SLACK_CHANNEL: "general" })).toThrow(/MACHINE_STATUS_SLACK_CHANNEL/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_STATUS_REPORT_DAY: "someday" })).toThrow(/MACHINE_STATUS_REPORT_DAY/);
  });

  it("reads the incident settings: on unless off, a Slack channel id, a JQL with a default, a Jira project for action items", () => {
    const defaults = loadConfig({ HOME: "/h" }).incidents;
    expect(defaults).toEqual({ enabled: true, slackChannel: null, jiraJql: "issuetype = Incident AND updated >= -1d", jiraProject: null });
    expect(loadConfig({ HOME: "/h", MACHINE_INCIDENTS: "off" }).incidents.enabled).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_INCIDENTS: "0" }).incidents.enabled).toBe(false);
    const set = loadConfig({ HOME: "/h", MACHINE_INCIDENT_SLACK_CHANNEL: " C0123ABC ", MACHINE_INCIDENT_JIRA_JQL: " project = OPS AND issuetype = Incident ", MACHINE_INCIDENT_JIRA_PROJECT: " OPS " }).incidents;
    expect(set).toMatchObject({ slackChannel: "C0123ABC", jiraJql: "project = OPS AND issuetype = Incident", jiraProject: "OPS" });
    expect(() => loadConfig({ HOME: "/h", MACHINE_INCIDENT_SLACK_CHANNEL: "#incidents" })).toThrow(/MACHINE_INCIDENT_SLACK_CHANNEL/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_INCIDENT_JIRA_PROJECT: "ops team" })).toThrow(/MACHINE_INCIDENT_JIRA_PROJECT/);
  });

  it("reads the GitHub poll settings", () => {
    expect(
      loadConfig({
        HOME: "/h",
        MACHINE_GITHUB_POLL: "a/b, c/d,",
        MACHINE_GITHUB_POLL_INTERVAL: "60",
        MACHINE_GITHUB_LABEL: "go",
      }).githubPoll,
    ).toEqual({ repos: ["a/b", "c/d"], intervalMs: 60_000, label: "go" });
  });

  it("rejects a bad poll interval or repo", () => {
    expect(() => loadConfig({ MACHINE_GITHUB_POLL_INTERVAL: "0" })).toThrow(/MACHINE_GITHUB_POLL_INTERVAL/);
    expect(() => loadConfig({ MACHINE_GITHUB_POLL_INTERVAL: "x" })).toThrow(/MACHINE_GITHUB_POLL_INTERVAL/);
    expect(() => loadConfig({ MACHINE_GITHUB_POLL: "nope" })).toThrow(/MACHINE_GITHUB_POLL/);
    expect(loadConfig({ HOME: "/h", MACHINE_GITHUB_PRS: "off", MACHINE_GITHUB_PRS_INTERVAL: "120" }).githubPrs).toEqual({ enabled: false, intervalMs: 120_000, allIntervalMs: 900_000 });
    expect(loadConfig({ HOME: "/h", MACHINE_GITHUB_PRS_ALL_INTERVAL: "1800" }).githubPrs.allIntervalMs).toBe(1_800_000);
    expect(() => loadConfig({ HOME: "/h", MACHINE_GITHUB_PRS_ALL_INTERVAL: "0" })).toThrow(/MACHINE_GITHUB_PRS_ALL_INTERVAL/);
    expect(loadConfig({ HOME: "/h", MACHINE_SHIP_POLL_INTERVAL: "5", MACHINE_SHIP_MAX_WAIT_DAYS: "3" }).shipPoll).toEqual({ intervalMs: 5_000 });
    expect(() => loadConfig({ HOME: "/h", MACHINE_SHIP_POLL_INTERVAL: "0" })).toThrow(/MACHINE_SHIP_POLL_INTERVAL/);
    // The five-day clock (`ship.sla.escalate_days`) names the release owners; no second, total-time cap exists, so the old variable is ignored.
    expect(() => loadConfig({ HOME: "/h", MACHINE_SHIP_MAX_WAIT_DAYS: "x" })).not.toThrow();
    expect(() => loadConfig({ MACHINE_GITHUB_PRS_INTERVAL: "0" })).toThrow(/MACHINE_GITHUB_PRS_INTERVAL/);
    expect(loadConfig({ HOME: "/h", GITHUB_TOKEN: "ghp_a", GH_TOKEN: "ghp_b" }).githubToken).toBe("ghp_a");
    expect(loadConfig({ HOME: "/h", GH_TOKEN: " ghp_b " }).githubToken).toBe("ghp_b");
  });

  it("reads the graph watch's interval: seconds, off to disable, anything else is refused", () => {
    expect(loadConfig({ HOME: "/h", MACHINE_GRAPH_INTERVAL: "30" }).graphIntervalSecs).toBe(30);
    expect(loadConfig({ HOME: "/h", MACHINE_GRAPH_INTERVAL: "off" }).graphIntervalSecs).toBeNull();
    expect(() => loadConfig({ HOME: "/h", MACHINE_GRAPH_INTERVAL: "soon" })).toThrow(/MACHINE_GRAPH_INTERVAL/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_GRAPH_INTERVAL: "0" })).toThrow(/MACHINE_GRAPH_INTERVAL/);
  });

  it("binds to the host in MACHINE_HOST, so a container can listen on every interface", () => {
    expect(loadConfig({ HOME: "/h", MACHINE_HOST: "0.0.0.0", MACHINE_API_TOKEN: "t" }).host).toBe("0.0.0.0");
  });

  it("reads the API token from MACHINE_API_TOKEN, else ~/.config/hardness/machine-api-token, else none", () => {
    expect(loadConfig({ HOME: "/h" }).apiToken).toBeNull();
    expect(loadConfig({ HOME: "/h", MACHINE_API_TOKEN: " s3cret " }).apiToken).toBe("s3cret");
    const home = mkdtempSync(join(tmpdir(), "home-"));
    mkdirSync(join(home, ".config", "hardness"), { recursive: true });
    writeFileSync(join(home, ".config", "hardness", "machine-api-token"), "from-file\n");
    expect(loadConfig({ HOME: home }).apiToken).toBe("from-file");
    expect(loadConfig({ HOME: home, MACHINE_API_TOKEN: "from-env" }).apiToken).toBe("from-env");
  });

  it("refuses to start beyond loopback without an API token, and says how to set one", () => {
    expect(() => loadConfig({ HOME: "/h", MACHINE_HOST: "0.0.0.0" })).toThrow(/MACHINE_API_TOKEN/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_HOST: "192.168.1.5" })).toThrow(/machine-api-token/);
    for (const host of ["127.0.0.1", "localhost", "::1", "127.0.0.2"]) {
      expect(loadConfig({ HOME: "/h", MACHINE_HOST: host }).host).toBe(host);
    }
  });

  it("rejects a port that is not a number", () => {
    expect(() => loadConfig({ MACHINE_PORT: "abc" })).toThrow(/MACHINE_PORT/);
  });

  it("reads a custom concurrency limit", () => {
    expect(loadConfig({ HOME: "/home/me", MACHINE_MAX_CONCURRENT: "8" }).maxConcurrentTasks).toBe(8);
  });

  it("reads the run slots, one by default, one to eight", () => {
    expect(loadConfig({ HOME: "/home/me" }).runSlots).toBe(1);
    expect(loadConfig({ HOME: "/home/me", MACHINE_RUN_SLOTS: "8" }).runSlots).toBe(8);
    for (const bad of ["0", "9", "1.5", "abc"]) expect(() => loadConfig({ MACHINE_RUN_SLOTS: bad })).toThrow(/MACHINE_RUN_SLOTS/);
  });

  it("rejects a concurrency limit that is not a positive integer", () => {
    expect(() => loadConfig({ MACHINE_MAX_CONCURRENT: "0" })).toThrow(/MACHINE_MAX_CONCURRENT/);
    expect(() => loadConfig({ MACHINE_MAX_CONCURRENT: "abc" })).toThrow(/MACHINE_MAX_CONCURRENT/);
  });

  it("requeues running tasks on shutdown unless told to escalate them", () => {
    expect(loadConfig({ HOME: "/home/me" }).restartPolicy).toBe("requeue");
    expect(loadConfig({ HOME: "/home/me", MACHINE_RESTART_POLICY: "escalate" }).restartPolicy).toBe("escalate");
    expect(() => loadConfig({ MACHINE_RESTART_POLICY: "resume" })).toThrow(/MACHINE_RESTART_POLICY/);
  });

  it("sweeps closed tasks' worktrees after a week unless told otherwise", () => {
    expect(loadConfig({ HOME: "/home/me" }).worktreeRetentionDays).toBe(1);
    expect(loadConfig({ HOME: "/home/me", MACHINE_WORKTREE_RETENTION_DAYS: "0" }).worktreeRetentionDays).toBe(0);
    expect(() => loadConfig({ MACHINE_WORKTREE_RETENTION_DAYS: "soon" })).toThrow(/MACHINE_WORKTREE_RETENTION_DAYS/);
  });

  it("has no spend ceilings unless you set them", () => {
    const config = loadConfig({ HOME: "/home/me" });
    expect(config.taskBudgetUsd).toBeNull();
    expect(config.dailyBudgetUsd).toBeNull();
    const set = loadConfig({ HOME: "/home/me", MACHINE_TASK_BUDGET_USD: "2.5", MACHINE_DAILY_BUDGET_USD: "40" });
    expect(set.taskBudgetUsd).toBe(2.5);
    expect(set.dailyBudgetUsd).toBe(40);
  });

  it("rejects a ceiling that is not a positive amount", () => {
    expect(() => loadConfig({ MACHINE_TASK_BUDGET_USD: "0" })).toThrow(/MACHINE_TASK_BUDGET_USD/);
    expect(() => loadConfig({ MACHINE_DAILY_BUDGET_USD: "lots" })).toThrow(/MACHINE_DAILY_BUDGET_USD/);
  });

  it("turns runtimes off with MACHINE_DISABLE_RUNTIMES, eve and jev only: every pack's default runs on claude", () => {
    expect(loadConfig({ HOME: "/home/me" }).disabledRuntimes).toEqual([]);
    expect(loadConfig({ HOME: "/home/me", MACHINE_DISABLE_RUNTIMES: "eve" }).disabledRuntimes).toEqual(["eve"]);
    expect(loadConfig({ HOME: "/home/me", MACHINE_DISABLE_RUNTIMES: " jev , eve,jev " }).disabledRuntimes).toEqual(["jev", "eve"]);
    expect(() => loadConfig({ HOME: "/home/me", MACHINE_DISABLE_RUNTIMES: "eve,claude" })).toThrow("MACHINE_DISABLE_RUNTIMES cannot turn off claude: every pack's default engine runs on it");
    expect(() => loadConfig({ HOME: "/home/me", MACHINE_DISABLE_RUNTIMES: "codex" })).toThrow(/MACHINE_DISABLE_RUNTIMES lists runtimes \(eve, jev\), got "codex"/);
  });

  it("reads monthly caps per engine or credential from MACHINE_ENGINE_BUDGETS, and refuses Claude, unknown names and bad amounts", () => {
    expect(loadConfig({ HOME: "/home/me", MACHINE_ENGINE_BUDGETS: "codex=0, openai=20,jev=5,openai:luna=2.5" }).engineBudgets).toEqual({ codex: 0, openai: 20, jev: 5, "openai:luna": 2.5 });
    expect(() => loadConfig({ HOME: "/home/me", MACHINE_ENGINE_BUDGETS: "claude=50" })).toThrow(/^MACHINE_ENGINE_BUDGETS: claude: no monthly cap on Claude/);
    expect(() => loadConfig({ HOME: "/home/me", MACHINE_ENGINE_BUDGETS: "gpt=5" })).toThrow(/^MACHINE_ENGINE_BUDGETS: gpt: not an engine or a credential/);
    expect(() => loadConfig({ HOME: "/home/me", MACHINE_ENGINE_BUDGETS: "openai=lots" })).toThrow('MACHINE_ENGINE_BUDGETS must list <engine or credential>=<USD> pairs, got "openai=lots"');
    expect(() => loadConfig({ HOME: "/home/me", MACHINE_ENGINE_BUDGETS: "openai=-1" })).toThrow(/MACHINE_ENGINE_BUDGETS must list/);
  });

  it("keeps everything on the host by default with a key, and names the four modes in the error", () => {
    expect(tracesConfig({ LMNR_PROJECT_API_KEY: "k" }, "/home/nobody")).toMatchObject({ mode: "host" });
    expect(tracesConfig({ LMNR_PROJECT_API_KEY: "k", MACHINE_TRACES: "host" }, "/home/nobody")).toMatchObject({ mode: "host" });
    expect(tracesConfig({ LMNR_PROJECT_API_KEY: "k", MACHINE_TRACES: "metadata" }, "/home/nobody")).toMatchObject({ mode: "metadata" });
    expect(tracesConfig({}, "/home/nobody")).toEqual({ mode: "off" });
    expect(() => tracesConfig({ MACHINE_TRACES: "all" }, "/home/nobody")).toThrow("MACHINE_TRACES must be off, metadata, host or full");
  });

  it("sends Slack text to a trace only for a person who says so in as many words", () => {
    for (const env of [{}, { MACHINE_TRACES: "full" }, { MACHINE_TRACES_SLACK_TEXT: "" }, { MACHINE_TRACES_SLACK_TEXT: "off" }]) expect(tracesConfig({ LMNR_PROJECT_API_KEY: "k", ...env }, "/home/nobody")).not.toHaveProperty("slackText");
    expect(tracesConfig({ LMNR_PROJECT_API_KEY: "k", MACHINE_TRACES_SLACK_TEXT: "on" }, "/home/nobody")).toMatchObject({ mode: "host", slackText: true });
    expect(() => tracesConfig({ MACHINE_TRACES_SLACK_TEXT: "yes" }, "/home/nobody")).toThrow("MACHINE_TRACES_SLACK_TEXT must be off or on");
  });

  it("turns traces off without a Laminar key, and on (host) with one", () => {
    expect(loadConfig({ HOME: "/home/me" }).traces).toEqual({ mode: "off" });
    expect(loadConfig({ HOME: "/home/me", LMNR_PROJECT_API_KEY: " key-1 " }).traces).toEqual({
      mode: "host",
      laminar: { projectApiKey: "key-1", baseUrl: "http://localhost", stageBaseUrl: "http://host.docker.internal", httpPort: 8000, grpcPort: 8001 },
    });
  });

  it("defaults to host only for a collector on this computer; any other address gets metadata, and says why", () => {
    const key = { LMNR_PROJECT_API_KEY: "k" };
    for (const local of ["http://localhost", "http://127.0.0.1", "http://127.1.2.3", "https://LOCALHOST", "http://lmnr-app"]) {
      const found = tracesConfig({ ...key, LMNR_BASE_URL: local }, "/home/nobody");
      expect(found, local).toMatchObject({ mode: "host" });
      expect(found).not.toHaveProperty("note");
    }
    for (const remote of ["https://laminar.example.com", "http://10.0.0.5", "http://192.168.1.9", "http://lmnr-app.evil.example", "http://localhost.evil.example", "http://127.0.0.1.evil.example"]) {
      const found = tracesConfig({ ...key, LMNR_BASE_URL: remote }, "/home/nobody");
      expect(found, remote).toMatchObject({ mode: "metadata", note: expect.stringContaining(remote) });
      expect((found as { note: string }).note).toContain("not on this computer");
    }
    // The owner's own word wins, a remote collector included, and no note is needed then.
    const asked = tracesConfig({ ...key, LMNR_BASE_URL: "https://laminar.example.com", MACHINE_TRACES: "host" }, "/home/nobody");
    expect(asked).toMatchObject({ mode: "host" });
    expect(asked).not.toHaveProperty("note");
    expect(tracesConfig({ ...key, LMNR_BASE_URL: "https://laminar.example.com", MACHINE_TRACES: "off" }, "/home/nobody")).toEqual({ mode: "off" });
  });

  it("reads MACHINE_TRACES and the LMNR_* address, and refuses a mode without a key or a bad value", () => {
    expect(loadConfig({ HOME: "/home/me", LMNR_PROJECT_API_KEY: "k", MACHINE_TRACES: "full", LMNR_BASE_URL: "http://lmnr-app/", LMNR_STAGE_BASE_URL: "http://lmnr-app", LMNR_HTTP_PORT: "8100", LMNR_GRPC_PORT: "8101" }).traces).toEqual({
      mode: "full",
      laminar: { projectApiKey: "k", baseUrl: "http://lmnr-app", stageBaseUrl: "http://lmnr-app", httpPort: 8100, grpcPort: 8101 },
    });
    expect(loadConfig({ HOME: "/home/me", LMNR_PROJECT_API_KEY: "k", MACHINE_TRACES: "off" }).traces).toEqual({ mode: "off" });
    expect(() => loadConfig({ HOME: "/home/me", MACHINE_TRACES: "full" })).toThrow(/^MACHINE_TRACES=full needs a Laminar project key: set LMNR_PROJECT_API_KEY/);
    expect(() => loadConfig({ HOME: "/home/me", LMNR_PROJECT_API_KEY: "k", MACHINE_TRACES: "loud" })).toThrow(/^MACHINE_TRACES must be off, metadata, host or full, got "loud"/);
    expect(() => loadConfig({ HOME: "/home/me", LMNR_PROJECT_API_KEY: "k", LMNR_HTTP_PORT: "x" })).toThrow(/^LMNR_HTTP_PORT must be a port number, got "x"/);
    expect(() => loadConfig({ HOME: "/home/me", LMNR_PROJECT_API_KEY: "k", LMNR_BASE_URL: "localhost:8000" })).toThrow(/^LMNR_BASE_URL must be a scheme and host without a port, like http:\/\/localhost, got "localhost:8000"/);
    expect(() => loadConfig({ HOME: "/home/me", LMNR_PROJECT_API_KEY: "k", LMNR_STAGE_BASE_URL: "host.docker.internal:8001" })).toThrow(/^LMNR_STAGE_BASE_URL must be a scheme and host without a port/);
  });

  it("reads the Laminar key from ~/.config/hardness/lmnr-project-api-key when the variable is unset", () => {
    const home = mkdtempSync(join(tmpdir(), "config-home-"));
    mkdirSync(join(home, ".config", "hardness"), { recursive: true });
    writeFileSync(join(home, ".config", "hardness", "lmnr-project-api-key"), "from-file\n");
    expect(tracesConfig({}, home)).toEqual({ mode: "host", laminar: { projectApiKey: "from-file", baseUrl: "http://localhost", stageBaseUrl: "http://host.docker.internal", httpPort: 8000, grpcPort: 8001 } });
    expect(tracesConfig({ LMNR_PROJECT_API_KEY: "from-env" }, home)).toMatchObject({ laminar: { projectApiKey: "from-env" } });
  });

  it("reads a custom retention window, including 0 to disable pruning", () => {
    expect(loadConfig({ HOME: "/home/me", MACHINE_RETENTION_DAYS: "30" }).retentionDays).toBe(30);
    expect(loadConfig({ HOME: "/home/me", MACHINE_RETENTION_DAYS: "0" }).retentionDays).toBe(0);
  });

  it("rejects a retention window that is not a non-negative integer", () => {
    expect(() => loadConfig({ MACHINE_RETENTION_DAYS: "-1" })).toThrow(/MACHINE_RETENTION_DAYS/);
    expect(() => loadConfig({ MACHINE_RETENTION_DAYS: "abc" })).toThrow(/MACHINE_RETENTION_DAYS/);
  });

  it("reads Jira when all three variables are set, refuses a partial set, and honours the off switch and the cloud id", () => {
    expect(loadConfig({ HOME: "/h" }).jira).toBeNull();
    const env = { HOME: "/h", MACHINE_JIRA_SITE: "https://acme.atlassian.net/", MACHINE_JIRA_EMAIL: "me@acme.com", MACHINE_JIRA_TOKEN: "tok" };
    expect(loadConfig(env).jira).toEqual({ site: "https://acme.atlassian.net", email: "me@acme.com", token: "tok", cloudId: null, tokenExpiresAt: null });
    expect(loadConfig({ ...env, MACHINE_JIRA_TOKEN_EXPIRES: "2027-01-31" }).jira?.tokenExpiresAt).toBe("2027-01-31");
    expect(() => loadConfig({ ...env, MACHINE_JIRA_TOKEN_EXPIRES: "next year" })).toThrow(/MACHINE_JIRA_TOKEN_EXPIRES must be an ISO date/);
    expect(loadConfig({ ...env, MACHINE_JIRA_CLOUD_ID: "1111-2222" }).jira?.cloudId).toBe("1111-2222");
    expect(loadConfig({ ...env, MACHINE_JIRA: "off" }).jira).toBeNull();
    expect(() => loadConfig({ HOME: "/h", MACHINE_JIRA_SITE: "https://acme.atlassian.net" })).toThrow(/go together/);
    expect(() => loadConfig({ ...env, MACHINE_JIRA_SITE: "acme.atlassian.net" })).toThrow(/MACHINE_JIRA_SITE must be the site's https url/);
  });

  it("reads the SLA defaults: a one-hour gate unless told otherwise, no cycle unless told, off for none", () => {
    expect(loadConfig({ HOME: "/h" }).sla).toEqual({ gateSecs: 172_800, cycleSecs: null });
    expect(loadConfig({ HOME: "/h", MACHINE_SLA_GATE: "30m", MACHINE_SLA_CYCLE: "3d" }).sla).toEqual({ gateSecs: 1800, cycleSecs: 259_200 });
    expect(loadConfig({ HOME: "/h", MACHINE_SLA_GATE: "off" }).sla.gateSecs).toBeNull();
    expect(() => loadConfig({ HOME: "/h", MACHINE_SLA_GATE: "soon" })).toThrow(/MACHINE_SLA_GATE must be a duration/);
  });
});

describe("MACHINE_ENGINE_RELAY", () => {
  it("is on by default, off with off, and never on without the egress proxy that serves it", () => {
    expect(loadConfig({ HOME: "/h" }).egress.relay).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_ENGINE_RELAY: "off" }).egress.relay).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_ENGINE_RELAY: "on" }).egress.relay).toBe(true);
    expect(loadConfig({ HOME: "/h", MACHINE_EGRESS: "off" }).egress.relay).toBe(false);
    expect(() => loadConfig({ HOME: "/h", MACHINE_ENGINE_RELAY: "maybe" })).toThrow(/MACHINE_ENGINE_RELAY/);
  });
});

describe("MACHINE_EGRESS and MACHINE_EGRESS_ENGINE_HOSTS", () => {
  it("are on and empty by default; off is the owner's switch", () => {
    expect(loadConfig({ HOME: "/h" }).egress).toEqual({ enabled: true, engineHosts: [], relay: true });
    expect(loadConfig({ HOME: "/h", MACHINE_EGRESS: "off" }).egress.enabled).toBe(false);
    expect(loadConfig({ HOME: "/h", MACHINE_EGRESS: "on" }).egress.enabled).toBe(true);
    expect(() => loadConfig({ HOME: "/h", MACHINE_EGRESS: "maybe" })).toThrow(/MACHINE_EGRESS/);
  });

  it("takes a comma list of host patterns, lowercased, and refuses one that is not", () => {
    expect(loadConfig({ HOME: "/h", MACHINE_EGRESS_ENGINE_HOSTS: " Gateway.Example.net , *.llm.example.com:8443 " }).egress.engineHosts).toEqual(["gateway.example.net", "*.llm.example.com:8443"]);
    expect(() => loadConfig({ HOME: "/h", MACHINE_EGRESS_ENGINE_HOSTS: "ok.example.com,10.0.0.1" })).toThrow(/MACHINE_EGRESS_ENGINE_HOSTS.*10\.0\.0\.1/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_EGRESS_ENGINE_HOSTS: "*" })).toThrow(/MACHINE_EGRESS_ENGINE_HOSTS/);
  });
});

describe("the machine sandbox policy file", () => {
  const home = () => mkdtempSync(join(tmpdir(), "sandbox-policy-"));
  const write = (path: string, text: string): string => {
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, text);
    return path;
  };

  it("an absent file is the defaults", () => {
    expect(loadConfig({ HOME: home() }).sandboxPolicy).toEqual(DEFAULT_MACHINE_POLICY);
    expect(loadConfig({ HOME: home(), MACHINE_SANDBOX_POLICY: "/nonexistent/sandbox.yaml" }).sandboxPolicy).toEqual(DEFAULT_MACHINE_POLICY);
  });

  it("reads ~/.config/hardness/sandbox.yaml, and MACHINE_SANDBOX_POLICY over it", () => {
    const dir = home();
    write(join(dir, ".config", "hardness", "sandbox.yaml"), "limits: { max_cpu: 4 }\n");
    expect(loadConfig({ HOME: dir }).sandboxPolicy.limits).toEqual({ max_cpu: 4, max_memory_gb: 1024, max_pids: 1024 });
    const other = write(join(dir, "other.yaml"), "egress: { deny: ['*.pastebin.com'], repo_hosts: deny }\n");
    expect(loadConfig({ HOME: dir, MACHINE_SANDBOX_POLICY: other }).sandboxPolicy.egress).toEqual({ deny: ["*.pastebin.com"], max_repo_hosts: 50, repo_hosts: "deny" });
  });

  it("refuses an invalid file, naming the file and the key", () => {
    const dir = home();
    const file = write(join(dir, "bad.yaml"), "limits: { max_cpu: 0 }\n");
    expect(() => loadConfig({ HOME: dir, MACHINE_SANDBOX_POLICY: file })).toThrow(/MACHINE_SANDBOX_POLICY.*bad\.yaml.*limits\.max_cpu/);
    const unknown = write(join(dir, "unknown.yaml"), "runtime: { default: runc, sneaky: 1 }\n");
    expect(() => loadConfig({ HOME: dir, MACHINE_SANDBOX_POLICY: unknown })).toThrow(/runtime\.sneaky/);
    const broken = write(join(dir, "broken.yaml"), "limits: [unclosed\n");
    expect(() => loadConfig({ HOME: dir, MACHINE_SANDBOX_POLICY: broken })).toThrow(/broken\.yaml/);
  });

  describe("the seccomp profile path", () => {
    const policyWith = (dir: string, seccomp: string): string => write(join(dir, "seccomp.yaml"), `seccomp: ${seccomp}\n`);
    const start = (dir: string, profile: string) => () => loadConfig({ HOME: dir, MACHINE_SANDBOX_POLICY: policyWith(dir, profile) });

    it("starts with a readable JSON profile", () => {
      const dir = home();
      const profile = write(join(dir, "profile.json"), '{"defaultAction":"SCMP_ACT_ERRNO"}');
      expect(start(dir, profile)().sandboxPolicy.seccomp).toBe(profile);
    });

    it("refuses a profile that does not exist, naming the key and the path", () => {
      const dir = home();
      const missing = join(dir, "gone.json");
      expect(start(dir, missing)).toThrow(`seccomp ${missing}`);
    });

    it("refuses a profile that is not a regular file", () => {
      const dir = home();
      const folder = join(dir, "folder.json");
      mkdirSync(folder);
      expect(start(dir, folder)).toThrow(`seccomp ${folder} is not a regular file`);
    });

    it.skipIf(process.getuid?.() === 0)("refuses a profile that cannot be read", () => {
      const dir = home();
      const profile = write(join(dir, "locked.json"), "{}");
      chmodSync(profile, 0o000);
      expect(start(dir, profile)).toThrow(`seccomp ${profile} cannot be read`);
    });

    it("refuses a profile that is not JSON", () => {
      const dir = home();
      const profile = write(join(dir, "bad.json"), "not json");
      expect(start(dir, profile)).toThrow(`seccomp ${profile} is not valid JSON`);
    });
  });
});

describe("sandbox policy keys that have no effect", () => {
  it("names bash_sandbox when it is on, and warns that the nested Bash sandbox was not built", () => {
    const on = { ...DEFAULT_MACHINE_POLICY, bash_sandbox: "on" as const };
    expect(sandboxPolicyNotes(on)).toEqual({ notInForce: ["bash_sandbox"], warnings: [expect.stringMatching(/bash_sandbox.*on.*nested Bash sandbox was not built.*RFC 0009.*no effect/)] });
  });

  it("names nothing when bash_sandbox is off", () => {
    expect(sandboxPolicyNotes(DEFAULT_MACHINE_POLICY)).toEqual({ notInForce: [], warnings: [] });
    expect(sandboxPolicyNotes(DEFAULT_MACHINE_POLICY, { relay: true })).toEqual({ notInForce: [], warnings: [] });
  });

  it("names SafeAgents' guard when the policy asks for a guard but the engine relay (or the egress proxy, which it needs) is off; the tool-call guard still runs", () => {
    const note = "guard.safeagents: needs the engine relay and the egress proxy; the tool-call guard runs on every engine";
    expect(sandboxPolicyNotes(DEFAULT_MACHINE_POLICY, { relay: false })).toEqual({ notInForce: ["guard.safeagents"], warnings: [`sandbox policy: ${note}`] });
    const untrustedOnly = { ...DEFAULT_MACHINE_POLICY, guard: { ...DEFAULT_MACHINE_POLICY.guard, trusted: "off" as const, untrusted: "block" as const } };
    expect(sandboxPolicyNotes(untrustedOnly, { relay: false }).notInForce).toEqual(["guard.safeagents"]);
    const off = { ...DEFAULT_MACHINE_POLICY, guard: { ...DEFAULT_MACHINE_POLICY.guard, trusted: "off" as const, untrusted: "off" as const } };
    expect(sandboxPolicyNotes(off, { relay: false })).toEqual({ notInForce: [], warnings: [] });
  });
});

describe("the MCP servers file", () => {
  const home = () => mkdtempSync(join(tmpdir(), "mcp-servers-"));
  const write = (path: string, text: string): string => {
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, text);
    return path;
  };

  it("an absent file is no servers, and untrusted cards denied", () => {
    expect(loadConfig({ HOME: home() }).mcp).toEqual({ servers: [], untrusted: "deny" });
  });

  it("reads ~/.config/hardness/mcp.yaml", () => {
    const dir = home();
    write(join(dir, ".config", "hardness", "mcp.yaml"), "servers:\n  - name: figma-desktop\n    transport: http\n    url: http://127.0.0.1:3845/mcp\n    credential: { kind: none }\n    tools: [get_screenshot]\n");
    expect(loadConfig({ HOME: dir }).mcp).toEqual({
      servers: [{ name: "figma-desktop", transport: "http", url: "http://127.0.0.1:3845/mcp", credential: { kind: "none" }, tools: ["get_screenshot"] }],
      untrusted: "deny",
    });
  });

  it("refuses an invalid file, naming the file and the key", () => {
    const dir = home();
    const file = write(join(dir, "mcp.yaml"), "servers:\n  - name: sb\n    transport: ftp\n    credential: { kind: none }\n    tools: []\n");
    expect(() => loadConfig({ HOME: dir, MACHINE_MCP_SERVERS: file })).toThrow(/MACHINE_MCP_SERVERS .*mcp.yaml: servers.0.transport/);
  });
});

describe("MACHINE_MAX_PER_STAGE", () => {
  it("reads MACHINE_MAX_PER_STAGE as stage=n pairs", () => {
    expect(loadConfig({ HOME: "/h" }).maxPerStage).toEqual({});
    expect(loadConfig({ HOME: "/h", MACHINE_MAX_PER_STAGE: "implementing=2, e2e=1" }).maxPerStage).toEqual({ implementing: 2, e2e: 1 });
    expect(() => loadConfig({ HOME: "/h", MACHINE_MAX_PER_STAGE: "implementing=0" })).toThrow(/MACHINE_MAX_PER_STAGE/);
    expect(() => loadConfig({ HOME: "/h", MACHINE_MAX_PER_STAGE: "flying=1" })).toThrow(/MACHINE_MAX_PER_STAGE/);
  });
});
