// The setup card's description is a fact (MA-007): the repository's name, with no instruction and no host path. setup.md holds the instruction.
// setupRepo is called on a stand-in `this`: the test reads only what it hands createTask, with no store behind it.
import { describe, expect, it, vi } from "vitest";

import { Pipeline } from "../pipeline.ts";

describe("Pipeline.setupRepo: the setup card's description (MA-007)", () => {
  it("names the repository by its basename, and holds no host path and no instruction", async () => {
    const createTask = vi.fn(async (input: { description: string }) => ({ id: "t1", ...input }));
    const dispatch = vi.fn(async () => ({ id: "t1" }));
    await Pipeline.prototype.setupRepo.call({ createTask, dispatch } as unknown as Pipeline, "/Users/someone/repos/app");
    const { description } = createTask.mock.calls[0]![0];
    expect(description).toBe("Repository: app.");
    expect(description).not.toContain("/Users/");
    expect(dispatch).toHaveBeenCalledWith("t1", { type: "start", setup: true });
  });
});
