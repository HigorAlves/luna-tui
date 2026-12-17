import { describe, expect, it } from "vitest";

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
    ["evidence storage", EVIDENCE_STORAGE, evidenceStoragePort],
    ["freeze", FREEZE, freezePort],
    ["image", IMAGE, imagePort],
  ] as const)("resolves the %s token to the adapter's object", (_name, token, port) => {
    expect(Container.get(token as never)).toBe(port);
  });

  it("binds no default to the credentials token: only bootstrap binds it, to the gated loader", () => {
    // An ungated default would give a stage the real token, past the runtime kill switch and the monthly caps.
    expect(() => Container.get(CREDENTIALS)).toThrow();
  });
});
