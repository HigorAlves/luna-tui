import { describe, expect, it } from "vitest";

import { lostInstallOf } from "../prepare-lint.ts";

describe("an install that a prepare command loses", () => {
  it("names the pip line of the incident and says to install into /work", () => {
    const note = lostInstallOf("python3 -m pip install --break-system-packages -r requirements-dev.txt");
    expect(note).toContain("python3 -m pip install");
    expect(note).toContain("/work");
  });

  it.each([
    [".venv/bin/pip install -r r.txt"],
    ["python3 -m venv .venv && .venv/bin/python -m pip install -r r.txt"],
    ["./venv/bin/python -m pip install -r r.txt"],
    ["pip install --target vendor -r r.txt"],
    ["pip install --prefix=vendor -r r.txt"],
    [". .venv/bin/activate && pip install -r r.txt"],
    ["source venv/bin/activate && pip install -r r.txt"],
    ["VIRTUAL_ENV=/work/.venv pip install -r r.txt"],
  ])("says nothing about %s", (command) => {
    expect(lostInstallOf(command)).toBeNull();
  });

  it.each([["mkdir -p config && printf \"x\" > config/local.cfg"], ["pnpm build:libs"], ["echo pip install"], ["pnpm install"], ["npm install"]])("says nothing about %s", (command) => {
    expect(lostInstallOf(command)).toBeNull();
  });

  it.each([["npm install -g tsx"], ["pnpm add --global tsx"], ["go install example.com/tool@v1"], ["pipx install black"], ["uv tool install ruff"], ["gem install rake"], ["cargo install ripgrep"], ["yarn global add x"], ["sudo pip3 install x"], ["mkdir a; pip install x"]])("gives a note for %s", (command) => {
    expect(lostInstallOf(command)).toContain("/work");
  });

  it("lets a gem install into a directory", () => {
    expect(lostInstallOf("gem install rake -i vendor/gems")).toBeNull();
  });

  it("tells a system package to go in the image", () => {
    const note = lostInstallOf("apt-get install -y libpq-dev");
    expect(note).toContain("sandbox.image.base");
    expect(note).toContain("devcontainer");
    expect(note).not.toContain("venv");
  });
});
