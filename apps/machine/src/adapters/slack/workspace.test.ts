// What several workspaces ask of the adapters: who the token is for, a whole thread, a token that follows no redirect, and a socket that stays stopped.
import { describe, expect, it, vi } from "vitest";

import { SlackSender, standingOf } from "../../application/slack-send.ts";
import { SlackError } from "../../application/slack.ts";
import { type SocketLike, SocketMode } from "./socket-mode.ts";
import { createSlack } from "./web-api.ts";

const answer = (body: unknown) => new Response(JSON.stringify(body), { status: 200 });

describe("the Web API", () => {
  it("says which workspace the token is for", async () => {
    const slack = createSlack("t", { fetch: async () => answer({ ok: true, user_id: "U1", user: "higor", team_id: "T1", team: "Acme", url: "https://acme.slack.com/" }) });
    expect(await slack.me()).toEqual({ id: "U1", name: "higor", team: { id: "T1", name: "Acme", url: "https://acme.slack.com/" } });
  });

  it("reads a thread page by page, its first message too", async () => {
    const pages = [{ ok: true, messages: [{ ts: "1.0", user: "U1", text: "root" }], response_metadata: { next_cursor: "n" } }, { ok: true, messages: [{ ts: "2.0", user: "U2", text: "reply", thread_ts: "1.0" }] }];
    const asked: string[] = [];
    const slack = createSlack("t", { fetch: async (_u, init) => (asked.push(String(init?.body)), answer(pages.shift())) });
    const thread = await slack.thread("C1", "1.0");
    expect([thread.messages.map((m) => m.text), thread.more]).toEqual([["root", "reply"], false]);
    expect(asked[1]).toContain("cursor=n");
  });

  it("stops after a few pages of an endless thread and says so", async () => {
    const slack = createSlack("t", { fetch: async () => answer({ ok: true, messages: [{ ts: "1.0" }], response_metadata: { next_cursor: "n" } }) });
    expect((await slack.thread("C1", "1.0")).more).toBe(true);
  });

  it("never follows a redirect with the token, in a call, a download or a bot's post, and gives up on one that hangs", async () => {
    const seen: RequestInit[] = [];
    const redirect = async (_u: unknown, init?: RequestInit) => (seen.push(init!), new Response(null, { status: 302, headers: { Location: "https://evil.example/" } }));
    await expect(createSlack("t", { fetch: redirect as typeof fetch }).me()).rejects.toThrow("HTTP 302");
    const files = [answer({ ok: true, file: { name: "a.md", mimetype: "text/markdown", url_private: "https://files.slack.com/a" } })];
    const download = async (u: unknown, init?: RequestInit) => files.pop() ?? redirect(u, init);
    await expect(createSlack("t", { fetch: download as typeof fetch }).downloadFile("F1")).rejects.toThrow("HTTP 302");
    const botFetch = async (_u: unknown, init?: RequestInit) => (seen.push(init!), answer({ ok: true, ts: "1.0" }));
    await new SlackSender({} as never).botPost(standingOf({ auto: true })!, { token: "xoxb", fetch: botFetch as typeof fetch }, { channel: "C1", text: "x" });
    expect(seen.length).toBe(3);
    for (const init of seen) expect([init.redirect, init.signal instanceof AbortSignal]).toEqual(["manual", true]);
  });

  it.each([
    ["an HTTP 500", () => new Response("x", { status: 500 }), true],
    ["an answer that is not JSON", () => new Response("<html>", { status: 200 }), true],
    ["`internal_error`, which Slack says may have done it", () => answer({ ok: false, error: "internal_error" }), true],
    ["`channel_not_found`", () => answer({ ok: false, error: "channel_not_found" }), false],
    ["a rate limit", () => new Response("{}", { status: 429, headers: { "Retry-After": "60" } }), false],
    ["a redirect", () => new Response(null, { status: 302 }), false],
  ])("says of %s whether the post may have gone out", async (_what, response, unknown) => {
    const error = await createSlack("t", { fetch: async () => response() }).postMessage("C1", "x").catch((e: unknown) => e);
    expect(error).toBeInstanceOf(SlackError);
    expect((error as SlackError).unknown).toBe(unknown);
  });

  it("downloads from no plain-http address", async () => {
    const slack = createSlack("t", { fetch: async () => answer({ ok: true, file: { name: "a.md", mimetype: "text/markdown", url_private: "http://files.slack.com/a" } }) });
    await expect(slack.downloadFile("F1")).rejects.toThrow("not a Slack address");
  });
});

describe("a socket", () => {
  it("stopped while its address was being asked for opens nothing", async () => {
    let give: (url: string) => void = () => {};
    const connect = vi.fn(() => ({ addEventListener: () => {}, send: () => {}, close: () => {} }) as SocketLike);
    const mode = new SocketMode({ openSocket: () => new Promise((resolve) => (give = resolve)), onEvent: () => {}, connect });
    const started = mode.start();
    mode.stop();
    give("wss://late");
    await started;
    expect(connect).not.toHaveBeenCalled();
  });

  it("of one workspace reconnects by itself while another's stays open", async () => {
    const make = () => {
      const listeners: Record<string, Array<(e: { data?: unknown }) => void>> = {};
      let opened = 0;
      const mode = new SocketMode({
        openSocket: async () => `wss://${++opened}`, onEvent: () => {}, sleep: async () => {},
        connect: () => ({ addEventListener: (t: string, l: (e: { data?: unknown }) => void) => void (listeners[t] ??= []).push(l), send: () => {}, close: () => {} }),
      });
      return { mode, fire: (t: string) => listeners[t]?.at(-1)?.({}), opened: () => opened };
    };
    const [one, two] = [make(), make()];
    await Promise.all([one.mode.start(), two.mode.start()]);
    one.fire("open");
    two.fire("open");
    one.fire("close");
    await vi.waitFor(() => expect(one.opened()).toBe(2));
    expect([two.opened(), two.mode.state]).toEqual([1, "connected"]);
  });
});
