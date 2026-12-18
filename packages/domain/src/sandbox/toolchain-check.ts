// `toolchains` in the project's settings (`node: "24"`) checked against the image a repository runs in. The probe finds each known tool
// with `command -v` and runs its version command. A pin compares only the parts it gives: `3.11.15` must match exactly, `3.11` any 3.11.x,
// `22` any 22.x. A missing tool, or a version that differs at the pin's precision, is a stop. A range, or a line the tool's pattern cannot
// read, is only a note. The probe is a script of fixed commands: the repository's text picks which of them run (by a known name), and is never part of the script.

interface Tool {
  name: string;
  /** Binaries to look for, in order; the version command runs on the first one found. */
  candidates: { bin: string; args: string }[];
  /** The tool's first version line: captures major, minor and patch (the last two may be absent). */
  shape: RegExp;
}

const TOOLS: Record<string, Tool> = {
  node: { name: "node", candidates: [{ bin: "node", args: "--version" }], shape: /^v(\d+)\.(\d+)\.(\d+)/ },
  python: { name: "python", candidates: [{ bin: "python3", args: "--version" }, { bin: "python", args: "--version" }], shape: /^Python (\d+)\.(\d+)(?:\.(\d+))?/ },
  go: { name: "go", candidates: [{ bin: "go", args: "version" }], shape: /go version go(\d+)\.(\d+)(?:\.(\d+))?/ },
  rust: { name: "rust", candidates: [{ bin: "rustc", args: "--version" }], shape: /^rustc (\d+)\.(\d+)\.(\d+)/ },
  java: { name: "java", candidates: [{ bin: "java", args: "-version" }], shape: /version "(\d+)(?:\.(\d+))?(?:\.(\d+))?/ },
  ruby: { name: "ruby", candidates: [{ bin: "ruby", args: "--version" }], shape: /^ruby (\d+)\.(\d+)\.(\d+)/ },
  pnpm: { name: "pnpm", candidates: [{ bin: "pnpm", args: "--version" }], shape: /^(\d+)\.(\d+)\.(\d+)/ },
};
TOOLS.cargo = TOOLS.rust!;

const PREFIX = "luna-tool:";
const MISSING = "luna-tool-missing:";
const EXACT = /^v?\d+(\.\d+){0,2}$/;

/** The shell script for the known tools among `toolchains`: `luna-tool:<name>=<first line>` or `luna-tool-missing:<name>` each; empty when none is known. */
export function toolchainProbe(toolchains: Record<string, string>): string {
  const names = [...new Set(Object.keys(toolchains).map((key) => TOOLS[key.toLowerCase()]).filter((t) => t !== undefined).map((t) => t!.name))];
  const tools = new Map(Object.values(TOOLS).map((t) => [t.name, t]));
  return names
    .map((name) => {
      const found = tools.get(name)!.candidates.map((c) => `if command -v ${c.bin} >/dev/null 2>&1; then printf '${PREFIX}${name}=%s\\n' "$( (${c.bin} ${c.args}) 2>&1 | head -n 1)"; `);
      return `${found.join("el")}else echo '${MISSING}${name}'; fi`;
    })
    .join("; ");
}

/** The numbers of a version line, or null when the tool's pattern does not read it. */
function partsOf(tool: Tool, line: string): number[] | null {
  const found = tool.shape.exec(line);
  if (!found) return null;
  const nums = [found[1], found[2], found[3]].map((n) => (n === undefined ? undefined : Number(n)));
  // Java 8 calls itself 1.8.
  if (tool.name === "java" && nums[0] === 1 && nums[1] !== undefined) return [nums[1], nums[2] ?? 0, 0];
  return [nums[0]!, nums[1] ?? 0, nums[2] ?? 0];
}

const clip = (text: string, max: number): string => {
  const flat = text.replace(/[^\x20-\x7e]/g, " ").trim();
  return flat.length > max ? `${flat.slice(0, max)}...` : flat;
};

/** What the image lacks of `toolchains`: `stop` lines end a card, `note` lines are only said. `output` is what the probe script printed. */
export function toolchainFindings(want: Record<string, string>, output: string): { stop: string[]; note: string[] } {
  const printed = new Map<string, string>();
  const missing = new Set<string>();
  for (const line of output.split("\n")) {
    if (line.startsWith(MISSING)) missing.add(line.slice(MISSING.length).trim());
    else if (line.startsWith(PREFIX)) {
      const eq = line.indexOf("=");
      if (eq > 0) printed.set(line.slice(PREFIX.length, eq), line.slice(eq + 1).trim());
    }
  }
  const stop: string[] = [];
  const note: string[] = [];
  for (const [key, wanted] of Object.entries(want)) {
    const tool = TOOLS[key.toLowerCase()];
    if (!tool) continue;
    const pin = clip(wanted, 40);
    const head = `toolchains ${key}:`;
    if (missing.has(tool.name)) {
      stop.push(`${head} the image has none, the settings want ${pin}`);
      continue;
    }
    const line = printed.get(tool.name) ?? "";
    const have = partsOf(tool, line);
    if (!have) {
      note.push(`${head} could not read the version (${clip(line, 60)}), the settings want ${pin}`);
      continue;
    }
    const shown = have.join(".");
    const trimmed = wanted.trim();
    if (EXACT.test(trimmed)) {
      const parts = trimmed.replace(/^v/, "").split(".").map(Number);
      if (parts.some((part, i) => part !== have[i])) stop.push(`${head} the image has ${shown}, the settings want ${pin}`);
      continue;
    }
    // A range never stops a card. A note only when its major clearly is not met.
    const range = /^(>=|\^|~)?\s*v?(\d+)(?:\.(\d+))?/.exec(trimmed);
    if (!range) continue;
    const major = Number(range[2]);
    const unmet = range[1] === ">=" ? have[0]! < major : have[0] !== major || (range[1] === "~" && range[3] !== undefined && have[1] !== Number(range[3]));
    if (unmet) note.push(`${head} the image has ${shown}, the settings want ${pin}`);
  }
  return { stop, note };
}

/** Stop and note lines together, for the repository's health row. */
export function toolchainWarnings(toolchains: Record<string, string>, probeOutput: string): string[] {
  const { stop, note } = toolchainFindings(toolchains, probeOutput);
  return [...stop, ...note];
}
