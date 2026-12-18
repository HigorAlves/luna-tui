// A prepare command runs in its own container, which is removed after it. Only /work and /cache stay. An install into the home folder or the
// system looks like a success and is gone for every later container. This reads a command and says so; it never changes what runs.

const SYSTEM_PACKAGES = new Set(["apt", "apt-get", "apk", "dnf", "yum"]);

/** Splits on `&&`, `||`, `;` and `|`, and drops leading `VAR=value` words and `sudo`. */
function partsOf(command: string): { words: string[]; env: string[] }[] {
  return command.split(/&&|\|\||;|\|/).map((part) => {
    const words = part.trim().split(/\s+/).filter(Boolean);
    const env: string[] = [];
    while (words[0] && (/^[A-Za-z_][A-Za-z0-9_]*=/.test(words[0]) || words[0] === "sudo")) env.push(words.shift()!);
    return { words, env };
  });
}

const has = (words: string[], ...flags: string[]): boolean => words.some((w) => flags.some((f) => w === f || w.startsWith(`${f}=`)));
const isPip = (tool: string): boolean => /^pip3?$/.test(tool);
const isPython = (tool: string): boolean => /^python3?(\.\d+)?$/.test(tool);

/** True when the part installs where a later container will not see it. */
function lostBy(words: string[]): boolean {
  const [tool = "", a = "", b = ""] = words;
  if (tool.includes("/")) return false;
  if (isPip(tool) || (isPython(tool) && a === "-m" && b === "pip")) {
    const rest = isPip(tool) ? words.slice(1) : words.slice(3);
    return rest[0] === "install" && !has(words, "-t", "--target", "--prefix", "--root");
  }
  if (tool === "pipx") return a === "install";
  if (tool === "uv") return a === "tool" && b === "install";
  if (tool === "go" || tool === "cargo") return a === "install";
  if (tool === "npm" || tool === "pnpm") return ["install", "i", "add"].includes(a) && has(words, "-g", "--global");
  if (tool === "yarn") return a === "global" && b === "add";
  if (tool === "gem") return a === "install" && !has(words, "-i", "--install-dir");
  return false;
}

/** A note for a command that installs into the container's home or system, or null. */
export function lostInstallOf(command: string): string | null {
  const parts = partsOf(command);
  let activated = false;
  for (const { words, env } of parts) {
    const [tool = "", a = ""] = words;
    if (env.some((w) => w.startsWith("VIRTUAL_ENV=")) || ((tool === "." || tool === "source") && a.endsWith("activate"))) activated = true;
    if (SYSTEM_PACKAGES.has(tool) && a === "install") return `\`${command}\` installs a system package; the prepare container is removed, so no later container has it. Put the package in the image (\`sandbox.image.base\` or the devcontainer).`;
    if (activated && (isPip(tool) || isPython(tool))) continue;
    if (lostBy(words)) return `\`${command}\` installs into the container's home or system; the prepare container is removed, so no later container has it. Install into /work (for example a venv) and call its tools by path.`;
  }
  return null;
}
