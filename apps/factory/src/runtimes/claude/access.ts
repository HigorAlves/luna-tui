// A pack's access as the Claude SDK's two tool lists: the Claude names for reading, writing, the
// web, subagents, skills, shell commands and the luna server. A golden test pins the result.
import type { Access } from "@hardness/contracts";

/** `granted`: the commands the machine's gate_resolve decision granted for this one run (StageInput `context.grantedCommands`), beside the pack's own. */
export function claudeTools(access: Access, workRoot = "/work", bridged: readonly string[] = [], granted: readonly string[] = []): { tools: string[]; allowedTools: string[] } {
  const allowedTools = [
    ...(access.read ? ["Read", "Glob", "Grep"] : []),
    ...(access.write ? ["Write", "Edit"] : []),
    ...(access.web ? ["WebFetch"] : []),
    ...(access.agent ? ["Agent"] : []),
    ...(access.skills ? ["Skill"] : []),
    ...access.luna.map((tool) => `mcp__luna__${tool}`),
    // The design tools the machine bridged for this run (RFC 0013), served on the luna server.
    ...bridged.map((name) => `mcp__luna__${name}`),
    // Models write `git -C /work log` as often as `git log`; the same command, so the same rule. The guard (apps/factory/src/core/guards/guards.ts)
    // drops a -C that names the worktree and refuses the rest.
    ...access.commands.flatMap((command) => [`Bash(${command}:*)`, ...(command.startsWith("git ") ? [`Bash(git -C ${workRoot} ${command.slice(4)}:*)`] : [])]),
    ...granted.filter((command) => !access.commands.includes(command)).map((command) => `Bash(${command}:*)`),
  ];
  // `tools` takes bare names (a scoped rule such as `Bash(git add:*)` is not a name and would
  // drop Bash); the scoped rules go to `allowedTools`, which is what dontAsk consults.
  return { tools: toolNames(allowedTools), allowedTools };
}

/** The tool names behind an allow-list: `Bash(git add:*)` and `Bash(npm:*)` are one `Bash`. */
function toolNames(allowed: string[]): string[] {
  return [...new Set(allowed.map((t) => t.replace(/\(.*\)$/, "")))];
}
