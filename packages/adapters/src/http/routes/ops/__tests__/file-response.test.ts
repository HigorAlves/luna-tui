// A file's bytes as an answer: never a page of this origin, and a range of it when one is asked for.
import type { EventEmitter } from "node:events";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { open } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Hono } from "hono";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { CONTENT_TYPES, contentTypeOf, fileResponse, rangeOf } from "../file-response.ts";

let dir: string;
let opened = 0;
let closed = 0;
beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "file-response-"));
  writeFileSync(join(dir, "ten"), "0123456789");
  writeFileSync(join(dir, "empty"), "");
});
afterAll(() => rmSync(dir, { recursive: true, force: true }));

const app = new Hono();
app.get("/:file", async (c) => {
  const handle = await open(join(dir, c.req.param("file")));
  opened++;
  (handle as unknown as EventEmitter).on("close", () => closed++);
  return fileResponse(c, { handle, size: (await handle.stat()).size }, c.req.query("name") ?? "shot.png");
});
const get = (path: string, range?: string, more: Record<string, string> = {}) => app.request(path, { headers: { ...(range ? { range } : {}), ...more } });

describe("the headers", () => {
  it("make it a download no browser runs, whatever the file is", async () => {
    for (const name of ["shot.png", "report.html", "drawing.svg", "x"]) {
      const response = await get(`/ten?name=${name}`);
      expect(response.headers.get("x-content-type-options")).toBe("nosniff");
      expect(response.headers.get("content-security-policy")).toBe("sandbox; default-src 'none'");
      expect(response.headers.get("content-disposition")).toBe(`attachment; filename="${name}"`);
      expect(response.headers.get("cross-origin-resource-policy")).toBe("same-origin");
      expect(response.headers.get("cache-control")).toBe("private, no-store");
      expect(await response.text()).toBe("0123456789");
    }
  });
  it("never name a type a browser would run", () => {
    for (const name of ["a.html", "a.HTM", "a.svg", "a.xml", "a.xhtml", "a.js", "a", "a.exe", "a.png.html"]) expect(contentTypeOf(name)).toBe("application/octet-stream");
    expect([contentTypeOf("a.png"), contentTypeOf("b.MP4"), contentTypeOf("c.har"), contentTypeOf("d.log")]).toEqual(["image/png", "video/mp4", "application/json", "text/plain"]);
    expect(CONTENT_TYPES.some((type) => /html|svg|xml|script/.test(type))).toBe(false);
  });
  it("carry no name that could end the header or leave a folder", async () => {
    const response = await get(`/ten?name=${encodeURIComponent('../a"\r\nX-Evil: 1;é.png')}`);
    expect(response.headers.get("content-disposition")).toMatch(/^attachment; filename="[A-Za-z0-9._-]+"$/);
    expect(response.headers.get("x-evil")).toBeNull();
  });
});

describe("Range", () => {
  it.each([
    ["bytes=0-3", "0123", "bytes 0-3/10"],
    ["bytes=7-", "789", "bytes 7-9/10"],
    ["bytes=-2", "89", "bytes 8-9/10"],
    ["bytes=-50", "0123456789", "bytes 0-9/10"],
    ["bytes=8-500", "89", "bytes 8-9/10"],
  ])("%s", async (range, text, said) => {
    const response = await get("/ten", range);
    expect([response.status, response.headers.get("content-range"), response.headers.get("content-length")]).toEqual([206, said, String(text.length)]);
    expect(await response.text()).toBe(text);
  });
  it.each(["bytes=10-", "bytes=90-100", "bytes=-0"])("%s is 416", async (range) => {
    const response = await get("/ten", range);
    expect([response.status, response.headers.get("content-range")]).toEqual([416, "bytes */10"]);
    expect(await response.json()).toMatchObject({ error: "range_not_satisfiable" });
  });
  it.each(["bytes=0-1,4-5", "bytes=5-2", "lines=1-2", "bytes=x-y", "bytes="])("%s is the whole file", async (range) => {
    const response = await get("/ten", range);
    expect([response.status, await response.text()]).toEqual([200, "0123456789"]);
  });
  it("is the whole file under If-Range: nothing here proves the bytes are the same", async () => {
    expect((await get("/ten", "bytes=0-1", { "if-range": '"x"' })).status).toBe(200);
  });
  it("of an empty file is none, and the file itself is empty", async () => {
    expect((await get("/empty", "bytes=0-1")).status).toBe(416);
    const response = await get("/empty");
    expect([response.status, response.headers.get("content-length"), await response.text()]).toEqual([200, "0", ""]);
  });
  it("says it takes one", async () => {
    expect((await get("/ten")).headers.get("accept-ranges")).toBe("bytes");
  });
  it("does not read a size no number holds", () => {
    expect(rangeOf("bytes=99999999999999999999-", 10)).toBe("unsatisfiable");
  });
});

describe("the open file", () => {
  it("is closed once sent, once abandoned, for a HEAD and for a range it does not have", async () => {
    for (const use of [
      async () => void (await (await get("/ten")).text()),
      async () => void (await (await get("/ten")).body!.cancel()),
      async () => void (await app.request("/ten", { method: "HEAD" })),
      async () => void (await get("/ten", "bytes=90-")),
      async () => void (await get("/empty")),
    ]) {
      await use();
      const deadline = Date.now() + 1000;
      while (closed < opened && Date.now() < deadline) await new Promise((resolve) => setTimeout(resolve, 5));
      expect(closed).toBe(opened);
    }
  });
  it("answers a HEAD with the headers alone", async () => {
    const response = await app.request("/ten", { method: "HEAD" });
    expect([response.status, response.headers.get("content-length"), await response.text()]).toEqual([200, "10", ""]);
  });
});
