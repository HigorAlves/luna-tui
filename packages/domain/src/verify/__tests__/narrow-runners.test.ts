import { describe, expect, it } from "vitest";

import { failingTestFiles, narrowedArgv } from "../base-rerun.ts";

const sh = (line: string): string[] => ["sh", "-c", line];

describe("narrowedArgv: pytest", () => {
  it("appends the files to each way of starting pytest, and keeps the flags", () => {
    const files = ["tests/test_a.py", "tests/b/test_c.py"];
    expect(narrowedArgv(["pytest"], files)).toEqual(["pytest", ...files]);
    expect(narrowedArgv(["python", "-m", "pytest", "-q", "-x"], files)).toEqual(["python", "-m", "pytest", "-q", "-x", ...files]);
    expect(narrowedArgv(["uv", "run", "pytest", "--maxfail=1"], files)).toEqual(["uv", "run", "pytest", "--maxfail=1", ...files]);
    expect(narrowedArgv(["poetry", "run", "pytest"], files)).toEqual(["poetry", "run", "pytest", ...files]);
    expect(narrowedArgv(sh("cd 'api' && CI=1 uv run pytest -k slow"), ["tests/test_a.py"])).toEqual(sh("cd 'api' && CI=1 uv run pytest -k slow tests/test_a.py"));
  });

  it("replaces the paths the line already names, since pytest would run them too", () => {
    expect(narrowedArgv(sh("pytest tests/ -q"), ["tests/test_a.py"])).toEqual(sh("pytest -q tests/test_a.py"));
    expect(narrowedArgv(["pytest", "tests/test_x.py::test_one"], ["tests/test_a.py"])).toEqual(["pytest", "tests/test_a.py"]);
  });

  it("gives up when an option's value cannot be told from a path, for a file that is not a python file, and for shell syntax", () => {
    expect(narrowedArgv(["pytest", "--pyargs", "pkg"], ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(["pytest", "-n4"], ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(["pytest", "--"], ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(["pytest"], ["tests/a.test.ts"])).toBeNull();
    expect(narrowedArgv(["pytest"], ["../x/test_a.py"])).toBeNull();
    expect(narrowedArgv(["pytest"], ["-c=evil.py"])).toBeNull();
    expect(narrowedArgv(sh("pytest | tee out"), ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(sh("pytest && echo done"), ["tests/test_a.py"])).toBeNull();
  });

  it("keeps an option's value out of the paths", () => {
    expect(narrowedArgv(["pytest", "-k", "slow", "-m", "unit", "tests"], ["tests/test_a.py"])).toEqual(["pytest", "-k", "slow", "-m", "unit", "tests/test_a.py"]);
  });

  it("narrows the runner at the end of a line whose setup has shell syntax, and keeps that setup as it is", () => {
    // A repository's check writes a config file and makes a secret before the run: the setup is its own, from its settings, and stays word for word.
    const setup = `mkdir -p config && printf "MODE = 1\\n" > config/local.cfg && TOKEN=$(python3 -c 'print(1)') ORIGINS='*' ENV=testing `;
    const run = "python3 -m pytest tests/ --ignore=tests/test_s3.py --deselect tests/test_a.py::test_b --cov=acme --cov-report=xml";
    expect(narrowedArgv(sh(setup + run), ["tests/test_x.py"])).toEqual(sh(`${setup}python3 -m pytest --ignore=tests/test_s3.py --deselect tests/test_a.py::test_b --cov=acme --cov-report=xml tests/test_x.py`));
  });

  it("gives up when the runner is not at the end of the line, or its own words have shell syntax", () => {
    expect(narrowedArgv(sh(`mkdir -p x && pytest -q && echo 'done'`), ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(sh(`mkdir -p x && pytest -q | tee 'out'`), ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(sh(`mkdir -p x && pytest -k "slow"`), ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(sh(`echo 'pytest' && make test`), ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(sh(`mkdir -p 'x' && echo pytest -q`), ["tests/test_a.py"])).toBeNull();
  });
});

describe("narrowedArgv: go", () => {
  it("narrows to the directory of each test file, not to a ... pattern, and keeps the flags", () => {
    expect(narrowedArgv(["go", "test", "./..."], ["pkg/a/a_test.go", "pkg/a/b_test.go", "pkg/c/c_test.go"])).toEqual(["go", "test", "./pkg/a", "./pkg/c"]);
    expect(narrowedArgv(sh("go test -race -count=1 -run Foo -timeout 5m ./pkg/..."), ["pkg/a/a_test.go"])).toEqual(sh("go test -race -count=1 -run Foo -timeout 5m ./pkg/a"));
    expect(narrowedArgv(sh("cd 'svc' && CGO_ENABLED=0 go test -v ./..."), ["x_test.go"])).toEqual(sh("cd 'svc' && CGO_ENABLED=0 go test -v ."));
  });

  it("narrows to the import path a failing output names", () => {
    expect(narrowedArgv(["go", "test", "./..."], ["github.com/acme/app/pkg/a/a_test.go"])).toEqual(["go", "test", "github.com/acme/app/pkg/a"]);
  });

  it("gives up for a value it cannot place, test-binary arguments, a file that is not a Go test file, and an unsafe directory", () => {
    expect(narrowedArgv(["go", "test", "-covermode", "atomic", "./..."], ["a_test.go"])).toBeNull();
    expect(narrowedArgv(["go", "test", "./...", "-args", "-x"], ["a_test.go"])).toBeNull();
    expect(narrowedArgv(["go", "test", "./..."], ["pkg/a/a.go"])).toBeNull();
    expect(narrowedArgv(["go", "test", "./..."], ["../a/a_test.go"])).toBeNull();
    expect(narrowedArgv(["go", "test", "./..."], ["pkg/a b/a_test.go"])).toBeNull();
    expect(narrowedArgv(["go", "build", "./..."], ["a_test.go"])).toBeNull();
    expect(narrowedArgv(sh("go test ./... | tee out"), ["a_test.go"])).toBeNull();
  });
});

describe("narrowedArgv: cargo", () => {
  it("maps an integration test file to its --test target, after cargo test, keeping the other arguments", () => {
    expect(narrowedArgv(["cargo", "test"], ["tests/api.rs", "tests/db_it.rs"])).toEqual(["cargo", "test", "--test", "api", "--test", "db_it"]);
    expect(narrowedArgv(sh("cargo test --release -- --nocapture"), ["tests/api.rs"])).toEqual(sh("cargo test --test api --release -- --nocapture"));
  });

  it("gives up for a file with inline tests, a nested or another crate's file, and a line that already picks targets or crates", () => {
    expect(narrowedArgv(["cargo", "test"], ["src/lib.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "test"], ["tests/api.rs", "src/lib.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "test"], ["tests/sub/api.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "test"], ["crates/x/tests/api.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "test", "--workspace"], ["tests/api.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "test", "-p", "x"], ["tests/api.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "test", "--lib"], ["tests/api.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "test", "--test", "other"], ["tests/api.rs"])).toBeNull();
    expect(narrowedArgv(["cargo", "nextest", "run"], ["tests/api.rs"])).toBeNull();
  });
});

describe("narrowedArgv: other commands", () => {
  it("gives up for make and for a command it does not know", () => {
    expect(narrowedArgv(["make", "test"], ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(sh("make test"), ["tests/test_a.py"])).toBeNull();
    expect(narrowedArgv(["mvn", "test"], ["src/test/FooTest.java"])).toBeNull();
    expect(narrowedArgv(["./run-tests.sh"], ["tests/test_a.py"])).toBeNull();
  });
});

describe("failingTestFiles: other runners", () => {
  it("names the file of each pytest FAILED or ERROR line once", () => {
    const out = [
      "=========== short test summary info ===========",
      "FAILED tests/test_a.py::test_one - AssertionError: nope",
      "FAILED tests/test_a.py::TestK::test_two",
      "ERROR tests/b/test_c.py - ImportError: no module",
      "========== 2 failed, 1 error in 0.40s ==========",
    ].join("\n");
    expect(failingTestFiles(out)).toEqual(["tests/test_a.py", "tests/b/test_c.py"]);
  });

  it("names a Go test file under its package's import path, from the file_test.go:line lines before the package's FAIL line", () => {
    const out = [
      "--- FAIL: TestOne (0.00s)",
      "    a_test.go:12: got 1, want 2",
      "FAIL",
      "FAIL\tgithub.com/acme/app/pkg/a\t0.004s",
      "ok  \tgithub.com/acme/app/pkg/b\t0.010s",
      "--- FAIL: TestTwo (0.00s)",
      "    c_test.go:7: boom",
      "    c_test.go:9: again",
      "FAIL\tgithub.com/acme/app/pkg/c\t0.003s",
    ].join("\n");
    expect(failingTestFiles(out)).toEqual(["github.com/acme/app/pkg/a/a_test.go", "github.com/acme/app/pkg/c/c_test.go"]);
    expect(narrowedArgv(["go", "test", "./..."], failingTestFiles(out))).toEqual(["go", "test", "github.com/acme/app/pkg/a", "github.com/acme/app/pkg/c"]);
  });

  it("names no Go file for a package without a dotted import path, a build failure, or a passing package", () => {
    expect(failingTestFiles("    a_test.go:3: x\nFAIL\tmyapp/pkg/a\t0.1s")).toEqual([]);
    expect(failingTestFiles("    a_test.go:3: x\nFAIL\tgithub.com/acme/app/a [build failed]")).toEqual([]);
    expect(failingTestFiles("    a_test.go:3: x\nok  \tgithub.com/acme/app/a\t0.1s")).toEqual([]);
  });

  it("names a cargo integration test file of a failed target, and none for a unit-test or doc-test target", () => {
    const out = [
      "     Running unittests src/lib.rs (target/debug/deps/app-0a1b2c)",
      "test result: FAILED. 1 passed; 1 failed; 0 ignored",
      "     Running tests/api.rs (target/debug/deps/api-3d4e5f)",
      "test result: FAILED. 0 passed; 1 failed; 0 ignored",
      "     Running tests/ok.rs (target/debug/deps/ok-6a7b8c)",
      "test result: ok. 2 passed; 0 failed; 0 ignored",
      "   Doc-tests app",
      "test result: FAILED. 0 passed; 1 failed; 0 ignored",
    ].join("\n");
    expect(failingTestFiles(out)).toEqual(["tests/api.rs"]);
  });

  it("is empty for an output no runner reads, and keeps the JS files first", () => {
    expect(failingTestFiles("Segmentation fault")).toEqual([]);
    expect(failingTestFiles(" FAIL  src/a.test.ts > x\nFAILED tests/test_a.py::t")).toEqual(["src/a.test.ts", "tests/test_a.py"]);
  });
});
