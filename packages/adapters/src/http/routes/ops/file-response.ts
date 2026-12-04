// A file's bytes as an answer (RFC 0015, "Logs and artifacts"). The page of `/docs` keeps the token on this
// origin, so nothing sent from here may ever run on it: always a download, never sniffed, in a sandbox with
// no source, and never under a type a browser would run.
import { Readable } from "node:stream";
import type { Context } from "hono";

import { safeName } from "@hardness/application/evidence";
import type { OpenedFile } from "@hardness/application/shared";

const TYPES: Record<string, string> = {
  png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg", gif: "image/gif", webp: "image/webp",
  mp4: "video/mp4", webm: "video/webm", mp3: "audio/mpeg", wav: "audio/wav", m4a: "audio/mp4",
  json: "application/json", har: "application/json", pdf: "application/pdf", zip: "application/zip",
  txt: "text/plain", log: "text/plain", md: "text/plain", jsonl: "text/plain", vtt: "text/plain", srt: "text/plain", patch: "text/plain", diff: "text/plain",
};
const OTHER = "application/octet-stream";

/** Every type a file is sent as, for the routes' document. */
export const CONTENT_TYPES: readonly string[] = [...new Set([...Object.values(TYPES), OTHER])];

/** The type of a file by its name: a page, a drawing or a script is only bytes. */
export function contentTypeOf(name: string): string {
  const extension = /\.([A-Za-z0-9]+)$/.exec(name)?.[1]?.toLowerCase();
  return (extension !== undefined && Object.hasOwn(TYPES, extension) && TYPES[extension]) || OTHER;
}

export type Range = { start: number; end: number };

/** The one range a `Range` header asks for; null for the whole file (none, several, or one that is not valid, which a server ignores). */
export function rangeOf(header: string | undefined, size: number): Range | "unsatisfiable" | null {
  const asked = /^bytes=(\d*)-(\d*)$/.exec(header?.trim() ?? "");
  if (!asked || (asked[1] === "" && asked[2] === "")) return null;
  if (asked[1] === "") {
    const last = Math.min(Number(asked[2]), size);
    return last === 0 ? "unsatisfiable" : { start: size - last, end: size - 1 };
  }
  const start = Number(asked[1]);
  const end = asked[2] === "" ? size - 1 : Number(asked[2]);
  if (asked[2] !== "" && end < start) return null;
  return start >= size ? "unsatisfiable" : { start, end: Math.min(end, size - 1) };
}

/** Sends the open file, or the range of it asked for, and closes it whatever becomes of the request. */
export async function fileResponse(c: Context, { handle, size }: OpenedFile, name: string): Promise<Response> {
  const file = safeName(name);
  const range = c.req.header("if-range") === undefined ? rangeOf(c.req.header("range"), size) : null;
  const headers = new Headers({
    "accept-ranges": "bytes",
    "cache-control": "private, no-store",
    "content-disposition": `attachment; filename="${file}"`,
    "content-security-policy": "sandbox; default-src 'none'",
    "cross-origin-resource-policy": "same-origin",
    "x-content-type-options": "nosniff",
  });
  if (range === "unsatisfiable") {
    await handle.close();
    headers.set("content-range", `bytes */${size}`);
    headers.set("content-type", "application/json");
    headers.delete("content-disposition");
    return new Response(JSON.stringify({ error: "range_not_satisfiable", message: `the file has ${size} bytes` }), { status: 416, headers });
  }
  const length = range ? range.end - range.start + 1 : size;
  headers.set("content-type", contentTypeOf(file));
  headers.set("content-length", String(length));
  if (range) headers.set("content-range", `bytes ${range.start}-${range.end}/${size}`);
  const status = range ? 206 : 200;
  if (length === 0 || c.req.raw.method === "HEAD") {
    await handle.close();
    return new Response(null, { status, headers });
  }
  // `end` is the size that was checked: a file that grows meanwhile is not sent past it. The stream closes the file, read or abandoned.
  const stream = handle.createReadStream({ start: range?.start ?? 0, end: range?.end ?? size - 1, autoClose: true });
  return new Response(Readable.toWeb(stream) as ReadableStream, { status, headers });
}
