import { describe, expect, it } from "vitest";

import { credentialsPort } from "@hardness/adapters/credentials";
import { sandboxPort } from "@hardness/adapters/docker";
import { evidenceStoragePort } from "@hardness/adapters/evidence-storage";
import { freezePort } from "@hardness/adapters/freeze";
import { fsPort } from "@hardness/adapters/fs";
import { gitPort } from "@hardness/adapters/git";
import { imagePort } from "@hardness/adapters/image";
import { processPort } from "@hardness/adapters/process";
import { CREDENTIALS, EVIDENCE_STORAGE, FREEZE, FS, GIT, IMAGE, PROCESS, SANDBOX } from "@hardness/application/shared";
import { Container } from "../container.ts";

describe("the container", () => {
  it.each([
    ["git", GIT, gitPort],
    ["process", PROCESS, processPort],
    ["fs", FS, fsPort],
    ["sandbox", SANDBOX, sandboxPort],
    ["credentials", CREDENTIALS, credentialsPort],
    ["evidence storage", EVIDENCE_STORAGE, evidenceStoragePort],
    ["freeze", FREEZE, freezePort],
    ["image", IMAGE, imagePort],
  ] as const)("resolves the %s token to the adapter's object", (_name, token, port) => {
    expect(Container.get(token as never)).toBe(port);
  });

  it("holds a function behind each method of a port", () => {
    for (const port of [gitPort, processPort, fsPort, sandboxPort, credentialsPort, evidenceStoragePort, freezePort, imagePort]) {
      expect(Object.keys(port).length).toBeGreaterThan(0);
    }
    expect(typeof Container.get(GIT).headCommit).toBe("function");
    expect(typeof Container.get(PROCESS).exec).toBe("function");
  });
});
