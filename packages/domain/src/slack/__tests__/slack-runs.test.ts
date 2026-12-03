import { describe, expect, it } from "vitest";

import { slackRuns } from "../slack-runs.ts";

const names: Record<string, string> = { U1: "higor" };
const runs = (text: string) => slackRuns(text, (id) => names[id]);

describe("the runs of a message", () => {
  it("are one plain run for plain text, with Slack's escapes undone", () => {
    expect(runs("a &lt;b&gt; &amp; c")).toEqual([{ text: "a <b> & c" }]);
    expect(runs("")).toEqual([]);
  });
  it("keep the styles, nested ones too, and leave a mark that closes nothing as it is", () => {
    expect(runs("it is *very _bad_* now ~no~")).toEqual([{ text: "it is " }, { text: "very ", style: ["bold"] }, { text: "bad", style: ["bold", "italic"] }, { text: " now " }, { text: "no", style: ["strike"] }]);
    expect(runs("2 * 3 * 4 and snake_case_name")).toEqual([{ text: "2 * 3 * 4 and snake_case_name" }]);
  });
  it("keep code as written, marks and all", () => {
    expect(runs("run `a *b* &lt;c&gt;` then")).toEqual([{ text: "run " }, { text: "a *b* <c>", style: ["code"] }, { text: " then" }]);
    expect(runs("see\n```\nconst a = `x`;\n*b*\n```\nok")).toEqual([{ text: "see\n" }, { text: "const a = `x`;\n*b*\n", style: ["pre"] }, { text: "ok" }]);
  });
  it("keep a link with its label, or its own address", () => {
    expect(runs("<https://a.example/x?y=1&amp;z=2|the doc> and <https://b.example> and <mailto:a@b.example|mail>")).toEqual([
      { text: "the doc", link: "https://a.example/x?y=1&z=2" }, { text: " and " }, { text: "https://b.example", link: "https://b.example" }, { text: " and " }, { text: "mail", link: "mailto:a@b.example" },
    ]);
    expect(runs("*<https://a.example|x>*")).toEqual([{ text: "x", style: ["bold"], link: "https://a.example" }]);
  });
  it("make no link of any other scheme", () => {
    for (const bad of ["<javascript:alert(1)|click>", "<file:///etc/passwd|f>", "<slack://x|y>"]) expect(runs(bad).some((r) => "link" in r)).toBe(false);
  });
  it("keep mentions by id, named", () => {
    expect(runs("<@U1> <@U2> <@U3|ana> <#C1|eng> <!subteam^S1|@platform> <!here>")).toEqual([
      { text: "@higor", user: "U1" }, { text: " " }, { text: "@U2", user: "U2" }, { text: " " }, { text: "@ana", user: "U3" }, { text: " " }, { text: "#eng", channel: "C1" }, { text: " " }, { text: "@platform", usergroup: "S1" }, { text: " " }, { text: "@here", broadcast: "here" },
    ]);
  });
  it("mark a quoted line", () => {
    expect(runs("&gt; they said *no*\nme")).toEqual([{ text: "they said ", style: ["quote"] }, { text: "no", style: ["quote", "bold"] }, { text: "\n", style: ["quote"] }, { text: "me" }]);
  });
  it("are bounded, and quick on a hostile text", () => {
    const many = runs("*a* ".repeat(5_000));
    expect(many.length).toBeLessThanOrEqual(500);
    const started = Date.now();
    for (const text of ["*".repeat(20_000), "_a".repeat(20_000), "`".repeat(20_000), "<".repeat(20_000), "*a ".repeat(20_000), "&gt;".repeat(20_000)]) runs(text);
    expect(Date.now() - started).toBeLessThan(2_000);
  });
});
