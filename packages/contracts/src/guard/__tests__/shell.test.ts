import { describe, expect, it } from "vitest";

import { DOWNLOADERS, GUARD_INTERPRETERS, SHELLS, basename, nestedScript, parseCommand, simpleCommands, unwrap } from "../shell.ts";

describe("parseCommand", () => {
  it("splits on && || ; & and a newline, and a pipe makes one pipeline of two commands", () => {
    expect(parseCommand("a && b || c; d & e\nf")).toEqual([[["a"]], [["b"]], [["c"]], [["d"]], [["e"]], [["f"]]]);
    expect(parseCommand("cat x | grep y |& wc")).toEqual([[["cat", "x"], ["grep", "y"], ["wc"]]]);
  });

  it("reads quotes and backslashes as one token each", () => {
    expect(parseCommand(`echo "a b" 'c d' e\\ f`)).toEqual([[["echo", "a b", "c d", "e f"]]]);
    expect(parseCommand(`git commit -m "fix; it && more"`)).toEqual([[["git", "commit", "-m", "fix; it && more"]]]);
    expect(parseCommand(`echo ""`)).toEqual([[["echo", ""]]]);
  });

  it("keeps a redirection's ampersand inside its token", () => {
    expect(parseCommand("make 2>&1 | tee log")).toEqual([[["make", "2>&1"], ["tee", "log"]]]);
    expect(parseCommand("make &>out.log")).toEqual([[["make", "&>out.log"]]]);
  });

  it("treats a subshell, a group and a substitution as spaces, so the command inside shows", () => {
    expect(parseCommand("(cd x && ls)")).toEqual([[["cd", "x"]], [["ls"]]]);
    expect(parseCommand("echo $(whoami)")).toEqual([[["echo", "whoami"]]]);
    expect(parseCommand("echo `id`")).toEqual([[["echo", "id"]]]);
  });

  it("does not throw on an open quote or an empty string", () => {
    expect(parseCommand("")).toEqual([]);
    expect(parseCommand(`echo "open`)).toEqual([[["echo", "open"]]]);
  });
});

describe("unwrap", () => {
  it("drops env assignments and wrappers, with their flags", () => {
    expect(unwrap(["FOO=1", "sudo", "-u", "me", "env", "-i", "node", "x.js"])).toEqual(["node", "x.js"]);
    expect(unwrap(["time", "nohup", "ls"])).toEqual(["ls"]);
  });

  it("leaves a plain command alone", () => {
    expect(unwrap(["git", "status"])).toEqual(["git", "status"]);
  });
});

describe("basename and the command sets", () => {
  it("reads the command name of a path", () => {
    expect(basename("/usr/bin/curl")).toBe("curl");
    expect(basename(undefined)).toBe("");
    expect(DOWNLOADERS.has("wget")).toBe(true);
    expect(GUARD_INTERPRETERS.has("python3")).toBe(true);
    expect(SHELLS.has("bash")).toBe(true);
    expect(SHELLS.has("node")).toBe(false);
  });
});

describe("nestedScript and simpleCommands", () => {
  it("returns the string a nested shell or eval runs", () => {
    expect(nestedScript(["bash", "-c", "ls | wc"])).toBe("ls | wc");
    expect(nestedScript(["sh", "-lc", "make"])).toBe("make");
    expect(nestedScript(["eval", "echo", "a"])).toBe("echo a");
    expect(nestedScript(["bash", "run.sh"])).toBeUndefined();
    expect(nestedScript(["ls", "-c"])).toBeUndefined();
  });

  it("lists every simple command of a chain", () => {
    expect(simpleCommands("a x | b && c")).toEqual([["a", "x"], ["b"], ["c"]]);
  });
});
