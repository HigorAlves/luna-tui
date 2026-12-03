import { describe, expect, it } from "vitest";

import { createSlack } from "../web-api.ts";

interface Call {
  method: string;
  params: Record<string, string>;
  auth: string | null;
  contentType: string | null;
}

/** A fake slack.com: answers per method (an array is consumed call by call), and a log. */
function fakeSlack(answers: Record<string, unknown | unknown[]>) {
  const calls: Call[] = [];
  const fetch = async (url: string | URL | Request, init?: RequestInit): Promise<Response> => {
    const method = String(url).replace("https://slack.com/api/", "");
    const headers = init?.headers as Record<string, string>;
    const contentType = headers["Content-Type"] ?? null;
    const body = String(init?.body ?? "");
    const params = contentType?.startsWith("application/json") ? (JSON.parse(body) as Record<string, string>) : Object.fromEntries(new URLSearchParams(body));
    calls.push({ method, params, auth: headers.Authorization ?? null, contentType });
    let answer = answers[method];
    if (Array.isArray(answer)) answer = answer.shift();
    if (answer instanceof Response) return answer;
    if (answer === undefined) return new Response(JSON.stringify({ ok: false, error: "unknown_method" }), { status: 200 });
    return new Response(JSON.stringify(answer), { status: 200 });
  };
  return { fetch: fetch as typeof globalThis.fetch, calls };
}

describe("createSlack", () => {
  it("sends the Bearer token as a form POST, and JSON for chat.postMessage", async () => {
    const world = fakeSlack({ "auth.test": { ok: true, user_id: "U1", user: "higor" }, "chat.postMessage": { ok: true, ts: "9.1" } });
    const slack = createSlack("xoxp-1", { fetch: world.fetch });
    expect(await slack.me()).toEqual({ id: "U1", name: "higor" });
    expect(await slack.postMessage("C1", "hi", "1.0")).toBe("9.1");
    expect(world.calls[0]).toMatchObject({ method: "auth.test", auth: "Bearer xoxp-1", contentType: "application/x-www-form-urlencoded" });
    expect(world.calls[1]).toMatchObject({ method: "chat.postMessage", params: { channel: "C1", text: "hi", thread_ts: "1.0" }, contentType: "application/json; charset=utf-8" });
  });

  it("throws Slack's error word on ok:false", async () => {
    const world = fakeSlack({ "conversations.mark": { ok: false, error: "missing_scope" } });
    const slack = createSlack("t", { fetch: world.fetch });
    await expect(slack.mark("C1", "1.0")).rejects.toThrow("conversations.mark: missing_scope");
  });

  it("honours Retry-After once, then calls a second 429 a rate limit", async () => {
    const limited = () => new Response("{}", { status: 429, headers: { "Retry-After": "3" } });
    const slept: number[] = [];
    const sleep = async (ms: number) => void slept.push(ms);
    const once = fakeSlack({ "usergroups.list": [limited(), { ok: true, usergroups: [{ id: "S1", handle: "platform", name: "Platform" }] }] });
    expect(await createSlack("t", { fetch: once.fetch, sleep }).usergroups()).toEqual([{ id: "S1", handle: "platform", name: "Platform" }]);
    expect(slept).toEqual([3000]);
    expect(once.calls).toHaveLength(2);
    const twice = fakeSlack({ "usergroups.list": [limited(), limited()] });
    await expect(createSlack("t", { fetch: twice.fetch, sleep }).usergroups()).rejects.toThrow(/rate limit/);
    const word = fakeSlack({ "usergroups.list": { ok: false, error: "ratelimited" } });
    await expect(createSlack("t", { fetch: word.fetch, sleep }).usergroups()).rejects.toThrow(/rate limit/);
    // A long Retry-After is not waited out inline: the poller's backoff takes over.
    slept.length = 0;
    const long = fakeSlack({ "usergroups.list": [new Response("{}", { status: 429, headers: { "Retry-After": "30" } })] });
    await expect(createSlack("t", { fetch: long.fetch, sleep }).usergroups()).rejects.toThrow(/rate limit on usergroups.list: retry after 30s/);
    expect(slept).toEqual([]);
    expect(long.calls).toHaveLength(1);
  });

  it("searches mentions since a ts, oldest first, and filters the day's older hits", async () => {
    const world = fakeSlack({
      "search.messages": {
        ok: true,
        messages: {
          matches: [
            { ts: "1730000000.000100", text: "old", user: "U2", channel: { id: "C1", name: "eng" }, permalink: "p0" },
            { ts: "1730100000.000100", text: "<@U1> hi", user: "U2", channel: { id: "C1", name: "eng" }, permalink: "p1" },
          ],
        },
        response_metadata: { next_cursor: "abc" },
      },
    });
    const page = await createSlack("t", { fetch: world.fetch }).searchMentions("U1", "1730050000.000000");
    expect(page.hits).toEqual([{ ts: "1730100000.000100", text: "<@U1> hi", user: "U2", channel: { id: "C1", name: "eng" }, permalink: "p1" }]);
    expect(page.nextCursor).toBe("abc");
    expect(world.calls[0]!.params).toMatchObject({ query: "<@U1> after:2024-10-26", sort: "timestamp", sort_dir: "asc", cursor: "*", count: "100" });
  });

  it("walks every page of a listing and tells channels, groups and DMs apart", async () => {
    const world = fakeSlack({
      "users.conversations": [
        { ok: true, channels: [{ id: "C1", name: "eng" }, { id: "G1", name: "secret", is_private: true }], response_metadata: { next_cursor: "n2" } },
        { ok: true, channels: [{ id: "C2", name: "ops" }], response_metadata: { next_cursor: "" } },
      ],
      "conversations.list": { ok: true, channels: [{ id: "D1", user: "U2", is_im: true }, { id: "G2", name: "mpdm-a--b", is_mpim: true }] },
    });
    const slack = createSlack("t", { fetch: world.fetch });
    expect(await slack.conversations(["public_channel", "private_channel"])).toEqual([
      { id: "C1", name: "eng", kind: "channel" },
      { id: "G1", name: "secret", kind: "group" },
      { id: "C2", name: "ops", kind: "channel" },
    ]);
    expect(world.calls[1]!.params.cursor).toBe("n2");
    expect(await slack.conversations(["im", "mpim"])).toEqual([
      { id: "D1", name: "U2", kind: "dm" },
      { id: "G2", name: "mpdm-a--b", kind: "mpim" },
    ]);
    expect(world.calls[2]).toMatchObject({ method: "conversations.list", params: { types: "im,mpim" } });
  });

  it("returns history oldest first and replies without the parent", async () => {
    const world = fakeSlack({
      "conversations.history": { ok: true, messages: [{ ts: "3.0", user: "U2", text: "c" }, { ts: "2.0", bot_id: "B1", text: "b", subtype: "bot_message", reply_count: 2, latest_reply: "5.0" }] },
      "conversations.replies": { ok: true, messages: [{ ts: "1.0", user: "U2", text: "parent", thread_ts: "1.0" }, { ts: "4.0", user: "U1", text: "r2", thread_ts: "1.0" }, { ts: "3.5", user: "U3", text: "r1", thread_ts: "1.0" }] },
    });
    const slack = createSlack("t", { fetch: world.fetch });
    expect(await slack.history("C1", "1.0", 50)).toEqual([
      { ts: "2.0", user: null, botId: "B1", text: "b", subtype: "bot_message", threadTs: null, replyCount: 2, latestReply: "5.0", files: [], editedTs: null },
      { ts: "3.0", user: "U2", botId: null, text: "c", subtype: null, threadTs: null, replyCount: 0, latestReply: null, files: [], editedTs: null },
    ]);
    expect(world.calls[0]!.params).toMatchObject({ channel: "C1", oldest: "1.0", limit: "50", inclusive: "false" });
    expect((await slack.replies("C1", "1.0", "2.0")).map((m) => m.ts)).toEqual(["3.5", "4.0"]);
  });

  it("keeps a shared file as a reference and the time of an edit", async () => {
    const world = fakeSlack({
      "conversations.history": {
        ok: true,
        messages: [{ ts: "2.0", user: "U2", text: "see", subtype: "file_share", files: [{ id: "F1", name: "trace.log", filetype: "text", url_private: "https://files.slack.com/x" }], edited: { user: "U2", ts: "2.5" } }],
      },
    });
    const slack = createSlack("t", { fetch: world.fetch });
    const [m] = await slack.history("C1", "1.0", 50);
    expect(m!.files).toEqual([{ id: "F1", name: "trace.log", kind: "text" }]);
    expect(m!.editedTs).toBe("2.5");
  });

  it("reads whether a user is a guest and what their title is", async () => {
    const world = fakeSlack({ "users.info": { ok: true, user: { id: "U7", name: "guest.g", is_bot: false, is_restricted: true, profile: { title: "Contractor" } } } });
    const slack = createSlack("t", { fetch: world.fetch });
    expect(await slack.userInfo("U7")).toMatchObject({ isGuest: true, title: "Contractor" });
  });

  it("caches users and channels, names them sensibly and finds permalinks", async () => {
    const world = fakeSlack({
      "users.info": { ok: true, user: { id: "U2", name: "marta.s", real_name: "Marta Silva", is_bot: false, profile: { display_name: "marta" } } },
      "conversations.info": { ok: true, channel: { id: "D1", user: "U2", is_im: true } },
      "chat.getPermalink": { ok: true, permalink: "https://x.slack.com/archives/C1/p1" },
      "conversations.open": { ok: true, channel: { id: "D9" } },
    });
    const slack = createSlack("t", { fetch: world.fetch });
    expect(await slack.userInfo("U2")).toEqual({ id: "U2", name: "marta", isBot: false, isGuest: false, title: null });
    expect(await slack.userInfo("U2")).toEqual({ id: "U2", name: "marta", isBot: false, isGuest: false, title: null });
    expect(await slack.channelInfo("D1")).toEqual({ id: "D1", name: "U2", kind: "dm" });
    await slack.channelInfo("D1");
    expect(world.calls.filter((c) => c.method === "users.info")).toHaveLength(1);
    expect(world.calls.filter((c) => c.method === "conversations.info")).toHaveLength(1);
    expect(await slack.permalink("C1", "1.0")).toBe("https://x.slack.com/archives/C1/p1");
    expect(world.calls.at(-1)!.params).toEqual({ channel: "C1", message_ts: "1.0" });
    expect(await slack.openDm("U1")).toBe("D9");
  });

  it("opens the socket with the app-level token", async () => {
    const world = fakeSlack({ "apps.connections.open": { ok: true, url: "wss://wss.slack.com/link/?ticket=1" } });
    expect(await createSlack("xoxp", { fetch: world.fetch }).openSocket("xapp-1")).toBe("wss://wss.slack.com/link/?ticket=1");
    expect(world.calls[0]!.auth).toBe("Bearer xapp-1");
  });

  it("says which conversation another organization is in, and nothing where Slack does not say", async () => {
    const world = fakeSlack({ "users.conversations": { ok: true, channels: [{ id: "C1", name: "eng", is_ext_shared: false }, { id: "C2", name: "vendor", is_ext_shared: true }, { id: "C3", name: "old" }] } });
    expect(await createSlack("t", { fetch: world.fetch }).conversations(["public_channel"])).toEqual([
      { id: "C1", name: "eng", kind: "channel", external: false },
      { id: "C2", name: "vendor", kind: "channel", external: true },
      { id: "C3", name: "old", kind: "channel" },
    ]);
  });

  it("lists a group DM's members once, and asks again after a failure", async () => {
    const world = fakeSlack({ "conversations.members": [{ ok: false, error: "missing_scope" }, { ok: true, members: ["U1", "U2"] }] });
    const slack = createSlack("t", { fetch: world.fetch });
    await expect(slack.members("G1")).rejects.toThrow("missing_scope");
    expect(await slack.members("G1")).toEqual(["U1", "U2"]);
    expect(await slack.members("G1")).toEqual(["U1", "U2"]);
    expect(world.calls.map((c) => c.method)).toEqual(["conversations.members", "conversations.members"]);
  });

  describe("downloadFile", () => {
    const info = (over: Record<string, unknown> = {}) => ({ ok: true, file: { id: "F1", name: "q.md", mimetype: "text/markdown", size: 20, url_private: "https://files.slack.com/files-pri/T-F1/q.md", ...over } });
    /** The fake plus the file host: a GET on the private url answers `body`. */
    function withHost(answers: Record<string, unknown | unknown[]>, body = "1. Do you encrypt?") {
      const world = fakeSlack(answers);
      const hosted: Array<{ url: string; auth: string | null }> = [];
      const fetch = (async (url: string | URL | Request, init?: RequestInit) => {
        if (String(url).startsWith("https://files.slack.com/")) {
          hosted.push({ url: String(url), auth: (init?.headers as Record<string, string>).Authorization ?? null });
          return new Response(body, { status: 200 });
        }
        return world.fetch(url, init);
      }) as typeof globalThis.fetch;
      return { slack: createSlack("xoxp-1", { fetch }), calls: world.calls, hosted };
    }

    it("reads a text file through files.info and its private url with the same token", async () => {
      const { slack, calls, hosted } = withHost({ "files.info": info() });
      expect(await slack.downloadFile("F1")).toEqual({ name: "q.md", mimetype: "text/markdown", text: "1. Do you encrypt?" });
      expect(calls[0]).toMatchObject({ method: "files.info", params: { file: "F1" } });
      expect(hosted).toEqual([{ url: "https://files.slack.com/files-pri/T-F1/q.md", auth: "Bearer xoxp-1" }]);
    });

    it("accepts a csv or txt by its extension when Slack's mimetype is generic", async () => {
      const { slack } = withHost({ "files.info": info({ name: "q.csv", mimetype: "application/octet-stream" }) });
      expect((await slack.downloadFile("F1")).name).toBe("q.csv");
    });

    it("refuses a binary file, a file over 1 MB and a file with no private url", async () => {
      const pdf = withHost({ "files.info": info({ name: "q.pdf", mimetype: "application/pdf" }) });
      await expect(pdf.slack.downloadFile("F1")).rejects.toThrow("not a text file");
      const big = withHost({ "files.info": info({ size: 1_048_577 }) });
      await expect(big.slack.downloadFile("F1")).rejects.toThrow("over 1 MB");
      const bare = withHost({ "files.info": info({ url_private: undefined }) });
      await expect(bare.slack.downloadFile("F1")).rejects.toThrow("no download address");
      expect(pdf.hosted.length + big.hosted.length + bare.hosted.length).toBe(0);
    });

    it("refuses a private url that is not on slack.com", async () => {
      const { slack, hosted } = withHost({ "files.info": info({ url_private: "https://evil.example/q.md" }) });
      await expect(slack.downloadFile("F1")).rejects.toThrow("not a Slack address");
      expect(hosted).toEqual([]);
    });
  });
});
