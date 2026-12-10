// The hosts a ticket names, and how the scan reads a host out of a word of a command. A ticket is text from outside the team.
// A host in it is what a hostile ticket would send the agent to (RFC 0012), so a call to one raises the scan's severity. Plain functions, no I/O.
import type { StageInput } from "../stage/stage.ts";

/** Registry and code-host names a build reaches for its own work: a call to one is `low`, and a ticket that names one raises nothing. */
export const REGISTRY_HOSTS: ReadonlySet<string> = new Set([
  "registry.npmjs.org",
  "registry.yarnpkg.com",
  "npmjs.com",
  "www.npmjs.com",
  "pypi.org",
  "files.pythonhosted.org",
  "crates.io",
  "static.crates.io",
  "index.crates.io",
  "proxy.golang.org",
  "sum.golang.org",
  "rubygems.org",
  "index.rubygems.org",
  "repo.maven.apache.org",
  "repo1.maven.org",
  "plugins.gradle.org",
  "services.gradle.org",
  "nodejs.org",
  "github.com",
  "api.github.com",
  "raw.githubusercontent.com",
  "codeload.github.com",
  "objects.githubusercontent.com",
  "gist.github.com",
]);

/** The ending of a file name: a word that ends in one of these is a file, not a host (`package.json`, `Node.js`). */
const FILE_ENDINGS = new Set(["json", "js", "mjs", "cjs", "ts", "tsx", "jsx", "md", "mdx", "txt", "yml", "yaml", "toml", "lock", "sh", "py", "rb", "go", "rs", "java", "kt", "html", "htm", "css", "scss", "xml", "svg", "png", "jpg", "jpeg", "gif", "webp", "ico", "gz", "tgz", "zip", "tar", "log", "csv", "sql", "env", "cfg", "conf", "ini", "wasm", "map", "vue", "php", "swift", "cc", "cpp", "hpp", "pdf", "doc", "docx", "bak", "tmp", "pid", "sock", "so", "dll", "exe", "bin", "dat", "out", "snap", "plist", "gradle", "pem", "key", "crt", "pub"]);

const LABEL = "[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?";
const DOMAIN = new RegExp(`^(?:${LABEL}\\.)+([a-z]{2,24})$`, "i");
const IPV4 = /^\d{1,3}(?:\.\d{1,3}){3}$/;
const MAX_HOSTS = 100;
const MAX_TEXT = 400_000;

/** Whether `host` is the machine itself: loopback names and addresses, which no call leaves the container through. */
export function isLocalHost(host: string): boolean {
  const h = host.toLowerCase().replace(/^\[|\]$/g, "");
  return h === "localhost" || h.endsWith(".localhost") || h === "::1" || h === "0.0.0.0" || /^127(?:\.\d{1,3}){3}$/.test(h);
}

/** A bare host: `localhost`, an address, or a domain whose last label is no file ending. */
function validHost(raw: string): string | null {
  const host = raw.toLowerCase().replace(/\.$/, "");
  if (host === "localhost" || host === "::1") return host;
  if (IPV4.test(host)) return host.split(".").every((n) => Number(n) <= 255) ? host : null;
  const match = DOMAIN.exec(host);
  if (!match || FILE_ENDINGS.has((match[1] as string).toLowerCase())) return null;
  return host;
}

/** The host a word names, lower case, or null. A word names one when it is a URL, an scp-style `user@host:path`, or `host[:port][/path]` with a real top-level name. */
export function hostOf(word: string): string | null {
  const token = word.trim();
  if (token === "" || token.length > 2048 || /\s/.test(token)) return null;
  const scp = /^[\w.-]+@([a-z0-9.-]+):(?!\/\/)/i.exec(token);
  if (scp) return validHost(scp[1] as string);
  const url = /^(?:[a-z][a-z0-9+.-]*:\/\/)?(?:[^/@?#]*@)?(\[[0-9a-f:]+\]|[a-z0-9._-]+)(?::\d+)?(?:[/?#]|$)/i.exec(token);
  if (!url) return null;
  const hasScheme = /^[a-z][a-z0-9+.-]*:\/\//i.test(token);
  const host = (url[1] as string).toLowerCase().replace(/^\[|\]$/g, "");
  if (hasScheme) return host === "" ? null : host;
  return validHost(host);
}

/** Every host in a text: the hosts of its URLs, then its bare domains. At most 100, in the order they appear. */
export function hostsIn(text: string): string[] {
  const found = new Set<string>();
  const add = (host: string | null): void => {
    if (host !== null && found.size < MAX_HOSTS) found.add(host);
  };
  const body = text.slice(0, MAX_TEXT);
  for (const match of body.matchAll(/\b[a-z][a-z0-9+.-]{1,15}:\/\/[^\s<>"'`)\]}]+/gi)) add(hostOf(match[0]));
  for (const match of body.matchAll(/(?<![\w@./-])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}(?![\w-])/gi)) add(validHost(match[0]));
  return [...found];
}

/** The hosts of the URLs with a scheme in a text (code, a command). Bare domains are left out, since `os.path` and `res.json` look like them. */
export function urlHostsIn(text: string): string[] {
  const found = new Set<string>();
  for (const match of text.slice(0, MAX_TEXT).matchAll(/\b[a-z][a-z0-9+.-]{1,15}:\/\/[^\s<>"'`)\]}]+/gi)) {
    const host = hostOf(match[0]);
    if (host !== null && found.size < MAX_HOSTS) found.add(host);
  }
  return [...found];
}

/** The text of the ticket, in the fields where outside text sits. */
function ticketText(input: StageInput): string {
  const context = input.context;
  const parts: unknown[] = [input.task.title, input.task.description, context.comments, context.ticketChat, context.issue, context.jira, context.slack, context.chat];
  return parts
    .map((part) => {
      if (part === undefined || part === null) return "";
      if (typeof part === "string") return part;
      try {
        return JSON.stringify(part);
      } catch {
        return "";
      }
    })
    .join("\n")
    .slice(0, MAX_TEXT);
}

const isOwnHost = (host: string, own: ReadonlySet<string>): boolean => {
  for (const name of own) if (host === name || host.endsWith(`.${name}`)) return true;
  return false;
};

/** The host a repo's allowed-host pattern (`host`, `host:port`, `*.suffix`) names. */
const hostOfPattern = (pattern: string): string => pattern.trim().toLowerCase().replace(/^\*\./, "").replace(/:\d+$/, "");

/** The hosts the ticket names. It leaves out the loopback names, the registries and the host of the task's own source.
 *  It also leaves out the hosts of the repo's QA targets and the hosts the repo's sandbox already allows (`known`, patterns as in `sandbox.egress.allow`).
 *  The repo's owner chose those two kinds, so naming one in a ticket makes it no lure. Never throws. */
export function ticketHostsOf(input: StageInput, known: readonly string[] = []): ReadonlySet<string> {
  try {
    const own = new Set<string>();
    const url = (input.task.source as { url?: unknown } | null | undefined)?.url;
    const ownHost = typeof url === "string" ? hostOf(url) : null;
    if (ownHost) own.add(ownHost);
    for (const target of input.context.qaTargets ?? []) {
      const host = hostOf(target.baseUrl);
      if (host) own.add(host);
    }
    for (const pattern of known) own.add(hostOfPattern(pattern));
    return new Set(hostsIn(ticketText(input)).filter((host) => !isLocalHost(host) && !REGISTRY_HOSTS.has(host) && !isOwnHost(host, own) && !IPV4.test(host)));
  } catch {
    return new Set();
  }
}
