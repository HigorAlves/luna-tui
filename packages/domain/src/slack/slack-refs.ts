// The references in a message, found by script: the model is not asked for them.
import type { SlackTriage } from "@hardness/contracts";

type Ref = SlackTriage["refs"][number];

const URL_RE = /https?:\/\/[^\s<>|]+/g;
const GITHUB = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/(\d+)(?![\w/])/;
const JIRA = /\b[A-Z][A-Z0-9]+-\d+\b/g;
// Look-alikes of a Jira key: standards, hashes and CVE ids.
const NOT_PROJECTS = new Set(["UTF", "SHA", "ISO", "CVE", "RFC", "AES", "MD", "TLS", "HTTP", "RSA"]);
const MAX_REFS = 20;

export function refsIn(text: string): Ref[] {
  const found: Ref[] = [];
  const add = (ref: Ref) => {
    if (!found.some((r) => r.kind === ref.kind && r.ref === ref.ref)) found.push(ref);
  };
  for (const raw of text.match(URL_RE) ?? []) {
    const url = raw.replace(/[.,;:!?)\]'"]+$/, "");
    const gh = GITHUB.exec(url);
    if (gh) add({ kind: gh[2] === "pull" ? "pr" : "issue", ref: `${gh[1]}#${gh[3]}` });
    else add({ kind: "url", ref: url });
  }
  // Keys inside a URL belong to the URL.
  for (const key of text.replace(URL_RE, " ").match(JIRA) ?? []) {
    if (!NOT_PROJECTS.has(key.slice(0, key.lastIndexOf("-")))) add({ kind: "jira", ref: key });
  }
  return found.slice(0, MAX_REFS);
}
