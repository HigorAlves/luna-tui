// The few posix path functions the scan needs. They are pure text, so this folder needs no `node:path` and the contracts package stays free of Node.

/** Joins and normalizes: `.` and `..` segments fold away, and a trailing slash goes. An empty result is `.`. */
export function normalize(path: string): string {
  const rooted = path.startsWith("/");
  const out: string[] = [];
  for (const part of path.split("/")) {
    if (part === "" || part === ".") continue;
    if (part === "..") {
      if (out.length > 0 && out[out.length - 1] !== "..") out.pop();
      else if (!rooted) out.push("..");
    } else out.push(part);
  }
  const joined = out.join("/");
  return rooted ? `/${joined}` : joined === "" ? "." : joined;
}

export const join = (...parts: string[]): string => normalize(parts.filter((part) => part !== "").join("/"));

export function dirname(path: string): string {
  const trimmed = path.length > 1 ? path.replace(/\/+$/, "") : path;
  const slash = trimmed.lastIndexOf("/");
  return slash === -1 ? "." : slash === 0 ? "/" : trimmed.slice(0, slash);
}

export const basename = (path: string): string => path.replace(/\/+$/, "").split("/").pop() ?? "";

export const posix = { normalize, join, dirname, basename };
