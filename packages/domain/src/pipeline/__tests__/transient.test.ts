import { describe, expect, it } from "vitest";

import { TRANSIENT_BACKOFF_MS, TRANSIENT_RETRIES, transientCause, transientError } from "../transient.ts";

const install = (reason: string, logTail = "") => ({ escalation: "env_broken", envBroken: true, step: "install", reason, logTail });

describe("a transient environment failure, which a retry can fix", () => {
  it("is retried twice, 30 s then 2 min apart", () => {
    expect(TRANSIENT_RETRIES).toBe(2);
    expect(TRANSIENT_BACKOFF_MS).toEqual([30_000, 120_000]);
  });

  it.each([
    ["a fetch that failed", "Internal Error: fetch failed"],
    ["a closed connection", "RequestError: socket hang up\n    at ... UND_ERR_SOCKET"],
    ["a reset connection", "Error: read ECONNRESET"],
    ["a registry timeout", "npm ERR! network request to https://registry.example.test/pkg failed, reason: connect ETIMEDOUT 1.2.3.4:443"],
    ["a DNS blip", "getaddrinfo EAI_AGAIN registry.example.test"],
    ["a protocol error through the proxy", "write EPROTO 00000000:error:0A000126:SSL routines::unexpected eof while reading"],
    ["a gateway error", "error An unexpected error occurred: \"https://registry.example.test/x: Request failed \\\"502 Bad Gateway\\\"\""],
  ])("is an install that failed on %s", (_what, tail) => {
    expect(transientCause(install("`yarn install` failed (exit 1), installing from yarn.lock", tail))).toMatch(/network|connection|registry|proxy/);
  });

  it.each([
    ["a lockfile that does not match", "YN0028: The lockfile would have been modified by this install, which is explicitly forbidden."],
    ["a checksum that is wrong", "YN0018: the remote archive does not match the expected checksum"],
    ["a full disk", "ENOSPC: no space left on device, write"],
    ["a host the allow-list blocks", "request to https://cdn.blocked.test/x.tgz failed: 403 blocked by the egress allow-list (fetch failed)"],
    ["a frozen lockfile that is out of date", "ERR_PNPM_OUTDATED_LOCKFILE Cannot install with \"frozen-lockfile\" because pnpm-lock.yaml is not up to date"],
  ])("is not an install that failed on %s: waiting does not fix it", (_what, tail) => {
    expect(transientCause(install("`yarn install` failed (exit 1), installing from yarn.lock", tail))).toBeNull();
  });

  it("is never a missing credential, an image, seccomp, a runtime or the network policy, whatever the text says", () => {
    for (const step of ["secrets", "seccomp", "runtime", "network", "checks"]) {
      expect(transientCause({ escalation: "env_broken", envBroken: true, step, reason: "fetch failed ECONNRESET" }), step).toBeNull();
    }
    expect(transientCause(install("`yarn` is not in the repository's image, installing from yarn.lock", "fetch failed"))).toBeNull();
    expect(transientCause(install("the card changes .npmrc, which differs from the repository's own", "fetch failed"))).toBeNull();
  });

  it("does not read the command line as the problem: a pnpm install that ran with --frozen-lockfile can still have lost its connection", () => {
    expect(transientCause(install("`pnpm install --frozen-lockfile --ignore-scripts` failed (exit 1), installing from pnpm-lock.yaml", "fetch failed"))).toMatch(/network/);
  });

  it("is only an environment escalation: any other stop is not retried", () => {
    expect(transientCause({ escalation: "too_complex", reason: "fetch failed" })).toBeNull();
    expect(transientCause({ reason: "fetch failed" })).toBeNull();
    expect(transientCause(undefined)).toBeNull();
  });
});

describe("a thrown error that a retry can fix", () => {
  it("is a container name that is already in use", () => {
    expect(transientError('docker: Error response from daemon: Conflict. The container name "/hardness-abc" is already in use by container "123".')).toBe("a container with the same name was still there");
  });

  it("is a protocol error from the egress proxy", () => {
    expect(transientError("egress proxy: protocol error while reading the request line")).toBe("the egress proxy answered with a protocol error");
  });

  it("is nothing else", () => {
    expect(transientError("cannot read properties of undefined")).toBeNull();
    expect(transientError("")).toBeNull();
  });
});
