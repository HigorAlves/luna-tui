import { describe, expect, it } from "vitest";

import { toolchainFindings, toolchainProbe, toolchainWarnings } from "../toolchain-check.ts";

describe("the probe", () => {
  it("is a script of fixed commands for the known tools only, never text from the repository", () => {
    const script = toolchainProbe({ node: "24", cargo: "1.99", "x; rm -rf /": "1", docker: "27" });
    expect(script).toContain("luna-tool:node=");
    expect(script).toContain("luna-tool:rust=");
    expect(script).not.toContain("rm -rf");
    expect(script).not.toContain("docker");
    expect(toolchainProbe({})).toBe("");
  });

  it("looks for each candidate binary with command -v before it runs a version command", () => {
    const script = toolchainProbe({ python: "3.11" });
    expect(script).toContain("command -v python3");
    expect(script).toContain("command -v python ");
    expect(script).toContain("luna-tool-missing:python");
    expect(script).not.toContain("python3 --version ||");
  });
});

describe("toolchains against what the image has", () => {
  const out = [
    "luna-tool:node=v22.3.0",
    "luna-tool-missing:go",
    "luna-tool:python=Python 3.11.2",
    "luna-tool:pnpm=10.4.1",
    "luna-tool:java=Picked up JAVA_TOOL_OPTIONS: -Xmx512m",
    "luna-tool:ruby=ruby 3.3.0 (2023-12-25 revision 5124f9ac75) [aarch64-linux]",
    "luna-tool:rust=rustc 1.99.0 (abc 2026-01-01)",
  ].join("\n");

  it("stops when the tool is missing", () => {
    expect(toolchainFindings({ go: "1.22.3" }, out)).toEqual({ stop: ["toolchains go: the image has none, the settings want 1.22.3"], note: [] });
  });

  it("compares only the parts the pin gives", () => {
    expect(toolchainFindings({ python: "3.11.15" }, out).stop).toEqual(["toolchains python: the image has 3.11.2, the settings want 3.11.15"]);
    expect(toolchainFindings({ python: "3.11" }, out)).toEqual({ stop: [], note: [] });
    expect(toolchainFindings({ python: "3.11.2", node: "22", pnpm: "v10", ruby: "3.3", rust: "1.99.0" }, out)).toEqual({ stop: [], note: [] });
    expect(toolchainFindings({ node: "24" }, out).stop).toEqual(["toolchains node: the image has 22.3.0, the settings want 24"]);
    expect(toolchainFindings({ python: "3.12" }, out).stop).toHaveLength(1);
  });

  it("never stops for a range, and notes one that is clearly not met", () => {
    expect(toolchainFindings({ node: ">=22", python: "~3.11", ruby: "^3", pnpm: "10.x" }, out)).toEqual({ stop: [], note: [] });
    const unmet = toolchainFindings({ node: ">=24", python: "~3.12" }, out);
    expect(unmet.stop).toEqual([]);
    expect(unmet.note).toEqual(["toolchains node: the image has 22.3.0, the settings want >=24", "toolchains python: the image has 3.11.2, the settings want ~3.12"]);
  });

  it("notes a line it cannot read, and never stops for it", () => {
    const got = toolchainFindings({ java: "21" }, out);
    expect(got.stop).toEqual([]);
    expect(got.note).toEqual(["toolchains java: could not read the version (Picked up JAVA_TOOL_OPTIONS: -Xmx512m), the settings want 21"]);
  });

  it("reads each tool's own words", () => {
    const lines = ["luna-tool:go=go version go1.22.3 linux/arm64", 'luna-tool:java=openjdk version "21.0.2" 2024-01-16', 'luna-tool:ruby=ruby 3.3.0 (x)'].join("\n");
    expect(toolchainFindings({ go: "1.22.3", java: "21.0.2", ruby: "3.3.0" }, lines)).toEqual({ stop: [], note: [] });
    expect(toolchainFindings({ java: "8" }, 'luna-tool:java=java version "1.8.0_392"')).toEqual({ stop: [], note: [] });
  });

  it("skips a tool it does not know", () => {
    expect(toolchainFindings({ mystery: "9" }, out)).toEqual({ stop: [], note: [] });
  });

  it("gives stop and note lines together for the health row", () => {
    expect(toolchainWarnings({ python: "3.12", java: "21" }, out)).toEqual([
      "toolchains python: the image has 3.11.2, the settings want 3.12",
      "toolchains java: could not read the version (Picked up JAVA_TOOL_OPTIONS: -Xmx512m), the settings want 21",
    ]);
  });
});
