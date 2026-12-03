// The planner's project of a repository: found, or made the first time anything names the repository, one at a time.
import { describe, expect, it } from "vitest";

import { FakePlannerStore } from "@hardness/testing/planner-fakes";
import { Planner } from "@application/tickets/planner.ts";
import { ProjectDirectory } from "../project-directory.ts";

const world = () => {
  const planner = new Planner(new FakePlannerStore());
  return { planner, directory: new ProjectDirectory(planner) };
};
const projects = async (planner: Planner) => (await planner.list("project")).items;

describe("ProjectDirectory", () => {
  it("makes the project of a repository from its name, and answers that one to every later call, whatever the case", async () => {
    const { directory, planner } = world();
    const id = await directory.projectOf("github.com/HigorAlves/Foundry");
    expect(await directory.projectOf("github.com/higoralves/foundry")).toBe(id);
    expect(await projects(planner)).toMatchObject([{ id, name: "foundry", prefix: "FOUNDRY", repo: "github.com/higoralves/foundry" }]);
  });

  it("takes the project a person made for the repository, and gives a new one a prefix nobody has", async () => {
    const { directory, planner } = world();
    const mine = await planner.create("project", { name: "Ops", prefix: "TUI", repo: "github.com/Acme/Ops" }, { key: "k", sent: {} });
    expect(await directory.projectOf("github.com/acme/ops")).toBe(mine.id);
    const other = await directory.projectOf("github.com/acme/tui");
    expect(other).not.toBe(mine.id);
    expect((await projects(planner)).find((p) => p.id === other)).toMatchObject({ prefix: "TUI2" });
  });

  it("makes one project of calls that race on one repository, and one each of the others", async () => {
    const { directory, planner } = world();
    const ids = await Promise.all(["a", "a", "b", "a", "b", "c", "a"].map((name) => directory.projectOf(`github.com/acme/${name}`)));
    expect(new Set(ids).size).toBe(3);
    expect(await projects(planner)).toHaveLength(3);
  });

  it("names none for what is not a GitHub repository, nor for an archived project's repository, and makes none", async () => {
    const { directory, planner } = world();
    expect(await directory.projectOf("gitlab.com/acme/app")).toBeNull();
    expect(await directory.projectOf("github.com/acme")).toBeNull();
    const old = await planner.create("project", { name: "Old", prefix: "OLD", repo: "github.com/acme/old", archived: true }, { key: "k", sent: {} });
    expect(old.archived).toBe(true);
    expect(await directory.projectOf("github.com/acme/old")).toBeNull();
    expect(await projects(planner)).toHaveLength(1);
  });

  it("makes none for an address with a dot segment, and caps a long name at the planner's 200 characters", async () => {
    const { directory, planner } = world();
    expect(await directory.projectOf("github.com/../x")).toBeNull();
    expect(await directory.projectOf("github.com/a/..")).toBeNull();
    expect(await directory.projectOf("github.com/a/.")).toBeNull();
    expect(await projects(planner)).toHaveLength(0);
    const id = await directory.projectOf(`github.com/acme/${"x".repeat(250)}`);
    expect((await projects(planner)).find((p) => p.id === id)!.name).toHaveLength(200);
  });

  it("answers the live project of a repository before an archived one", async () => {
    const { directory, planner } = world();
    await planner.create("project", { name: "Old", prefix: "OLD", repo: "github.com/acme/app", archived: true }, { key: "a", sent: {} });
    const live = await planner.create("project", { name: "App", prefix: "APP", repo: "github.com/acme/app" }, { key: "b", sent: {} });
    expect(await directory.projectOf("github.com/acme/app")).toBe(live.id);
  });
});
