import { describe, expect, it } from "vitest";

import { plannedMissingModule } from "../planned-module.ts";

// DISC-53's plan: a new lambda, a new export from the shared UI package.
const touchpoints = ["apps/lambdas/evaluation", "apps/lambdas/evaluation/src/app.ts", "apps/lambdas/evaluation/src/routes/forms.routes.ts", "packages/ui/package.json", "packages/ui/src/evaluation", "packages/domain/src/Evaluation/Evaluation.entity.ts"];

describe("plannedMissingModule: a red that fails only because the code the plan creates is not there yet", () => {
  it("takes a module the plan creates inside a planned folder (the new lambda's test harness)", () => {
    expect(plannedMissingModule("Error: Cannot find module 'apps/lambdas/evaluation/src/testing/setup.ts' (lambda missing)", touchpoints)).toBe("apps/lambdas/evaluation/src/testing/setup.ts");
  });

  it("takes a module named relative to the test that imports it (`/src/app` from the lambda's own test)", () => {
    expect(plannedMissingModule("Error: Cannot find module '/src/app' imported from apps/lambdas/evaluation/src/app.test.ts", touchpoints)).toBe("apps/lambdas/evaluation/src/app");
    expect(plannedMissingModule("Error: Cannot find module './routes/forms.routes' imported from apps/lambdas/evaluation/src/app.test.ts", touchpoints)).toBe("apps/lambdas/evaluation/src/routes/forms.routes");
  });

  it("takes an export the plan adds to a package whose package.json it touches", () => {
    expect(plannedMissingModule('Error: "./evaluation" is not exported under the conditions ["node","development","import"] from package @discover/ui', touchpoints)).toBe("packages/ui/package.json");
    expect(plannedMissingModule('Error: "./evaluation" is not exported from package @discover/ui (ui.contract.test.ts: 0 tests)', touchpoints)).toBe("packages/ui/package.json");
    // Node names the package by its folder in node_modules (DISC-53's S26, S27).
    expect(plannedMissingModule('Error: "./evaluation" is not exported under the conditions ["node","development","import"] from package /work/node_modules/@discover/ui', touchpoints)).toBe("packages/ui/package.json");
    expect(plannedMissingModule('Error: "./evaluation" is not exported from package /work/node_modules/@discover/application', touchpoints)).toBeNull();
  });

  it("takes an existence check or an ENOENT on a planned file: the writer's guard for code the plan creates (DISC-53's third round)", () => {
    expect(plannedMissingModule("AssertionError: apps/lambdas/evaluation/src/app.ts exists: expected false to be true", touchpoints)).toBe("apps/lambdas/evaluation/src/app.ts");
    expect(plannedMissingModule("Error: ENOENT: no such file or directory, open '/work/apps/lambdas/evaluation/src/routes/forms.routes.ts'", touchpoints)).toBe("apps/lambdas/evaluation/src/routes/forms.routes.ts");
    expect(plannedMissingModule("AssertionError: apps/api/src/app.ts exists: expected false to be true", touchpoints)).toBeNull();
    expect(plannedMissingModule("AssertionError: apps/lambdas/evaluation/src/app.ts exists: expected true to be false", touchpoints)).toBeNull();
  });

  it("matches a root import by a planned file ending in it, and never waives a path that doubles a folder (DISC-53's S6)", () => {
    expect(plannedMissingModule("Error: Cannot find module '/evaluation/src/app' imported from apps/lambdas/evaluation/src/legacyContract.integration.test.ts", touchpoints)).toBe("apps/lambdas/evaluation/src/app.ts");
    expect(plannedMissingModule("Error: Cannot find module '/evaluation/src/nope' imported from apps/lambdas/evaluation/src/x.test.ts", touchpoints)).toBeNull();
  });

  it("resolves against the scenario's test file when the output names the importer without its folder, or names none (DISC-53's S11)", () => {
    const file = "apps/lambdas/evaluation/src/app.test.ts";
    expect(plannedMissingModule("Error: Cannot find module '/src/app' imported from app.test.ts", touchpoints, file)).toBe("apps/lambdas/evaluation/src/app");
    expect(plannedMissingModule("Error: Cannot find module './routes/forms.routes'", touchpoints, file)).toBe("apps/lambdas/evaluation/src/routes/forms.routes");
    expect(plannedMissingModule("Error: Cannot find module '/src/app' imported from other.test.ts", touchpoints, file)).toBeNull();
  });

  it("reads a path under the container's checkout (/work/...) as repo-relative: Node names the importer by its absolute path (DISC-53's sixth attempt)", () => {
    expect(plannedMissingModule("Error: Cannot find module './app' imported from /work/apps/lambdas/evaluation/src/app.integration.test.ts", touchpoints)).toBe("apps/lambdas/evaluation/src/app");
    expect(plannedMissingModule("Error: Cannot find module '/work/apps/lambdas/evaluation/src/app'", touchpoints)).toBe("apps/lambdas/evaluation/src/app");
  });

  describe("Python: the runner's own words for a module, a name or a file the plan creates", () => {
    // A plan that adds a package, a model in a package's __init__, and a migration.
    const py = ["acme/billing", "acme/billing/fees.py", "acme/models/__init__.py", "acme/models/fee.py", "migrations/versions/0042_fees.py", "tools/report.py"];

    it("takes a missing module by its dotted name: a package folder, a .py file or its __init__.py", () => {
      expect(plannedMissingModule("E   ModuleNotFoundError: No module named 'acme.billing'", py)).toBe("acme/billing");
      expect(plannedMissingModule("ModuleNotFoundError: No module named 'acme.billing.fees'", py)).toBe("acme/billing/fees.py");
      expect(plannedMissingModule("ModuleNotFoundError: No module named 'acme.models.fee'", py)).toBe("acme/models/fee.py");
      expect(plannedMissingModule("ModuleNotFoundError: No module named 'tools.report'", py)).toBe("tools/report.py");
    });

    it("takes a name the plan adds to a module it touches", () => {
      expect(plannedMissingModule("AttributeError: module 'acme.models' has no attribute 'Fee' (tests/test_fee.py:48)", py)).toBe("acme/models/__init__.py");
      expect(plannedMissingModule("ImportError: cannot import name 'Fee' from 'acme.models' (/work/acme/models/__init__.py)", py)).toBe("acme/models/__init__.py");
    });

    it("takes a name that is a submodule the plan creates in a package it does not touch (`from acme.services import invoices`)", () => {
      const services = ["acme/services/invoices.py"];
      expect(plannedMissingModule("E   ImportError: cannot import name 'invoices' from 'acme.services' (/work/acme/services/__init__.py)", services)).toBe("acme/services/invoices.py");
      expect(plannedMissingModule("AttributeError: module 'acme.services' has no attribute 'invoices'", services)).toBe("acme/services/invoices.py");
      expect(plannedMissingModule("ImportError: cannot import name 'payments' from 'acme.services' (/work/acme/services/__init__.py)", services)).toBeNull();
    });

    it("takes a planned file that is not there yet", () => {
      expect(plannedMissingModule("E   FileNotFoundError: [Errno 2] No such file or directory: '/work/migrations/versions/0042_fees.py'", py)).toBe("migrations/versions/0042_fees.py");
    });

    it("leaves a dependency, a module the plan does not touch and a file outside the plan to the judge", () => {
      expect(plannedMissingModule("ModuleNotFoundError: No module named 'stripe'", py)).toBeNull();
      expect(plannedMissingModule("ModuleNotFoundError: No module named 'acme.billling'", py)).toBeNull();
      expect(plannedMissingModule("AttributeError: module 'acme.users' has no attribute 'Fee'", py)).toBeNull();
      expect(plannedMissingModule("FileNotFoundError: [Errno 2] No such file or directory: '/work/config/local.cfg'", py)).toBeNull();
      expect(plannedMissingModule("ModuleNotFoundError: No module named 'acme.billing..fees'", py)).toBeNull();
    });
  });

  it("leaves everything else to the judge: an assertion, a third-party package, a typo outside the plan, an export of a package the plan does not touch", () => {
    expect(plannedMissingModule("AssertionError: expected 404 to be 200", touchpoints)).toBeNull();
    expect(plannedMissingModule("Error: Cannot find module 'lodash-es'", touchpoints)).toBeNull();
    expect(plannedMissingModule("Error: Cannot find module 'apps/lambdas/evalution/src/app'", touchpoints)).toBeNull();
    expect(plannedMissingModule("Error: Cannot find module './nope' imported from apps/api/src/x.test.ts", touchpoints)).toBeNull();
    expect(plannedMissingModule('Error: "./forms" is not exported from package @discover/application', touchpoints)).toBeNull();
    expect(plannedMissingModule("Error: Cannot find module 'apps/lambdas/evaluation/../../../etc/passwd'", touchpoints)).toBeNull();
  });
});
