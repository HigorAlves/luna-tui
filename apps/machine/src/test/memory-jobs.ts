// The jobs' store and keys in memory; job-store.test.ts holds the store to the Postgres one.
import type { Job } from "@hardness/contracts";

import type { JobKeys, JobStore } from "../application/job-store.ts";

export function memoryJobStore(): JobStore {
  const rows = new Map<string, Job>();
  const iso = (at: Date | undefined) => at?.toISOString();
  return {
    async insert({ id, kind, at }) {
      const job: Job = { id, kind, state: "queued", createdAt: at.toISOString(), startedAt: null, finishedAt: null, error: null, result: null };
      rows.set(id, job);
      return job;
    },
    async update(id, from, { startedAt, finishedAt, ...change }) {
      const job = rows.get(id);
      if (!job || !from.includes(job.state)) return null;
      const next = { ...job, ...change, ...(startedAt ? { startedAt: iso(startedAt)! } : {}), ...(finishedAt ? { finishedAt: iso(finishedAt)! } : {}) };
      rows.set(id, next);
      return next;
    },
    get: async (id) => rows.get(id) ?? null,
    list: async (since) => [...rows.values()].filter((j) => Date.parse(j.createdAt) > since.getTime()).sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt)),
    async failLeft(at, error) {
      const left = [...rows.values()].filter((j) => j.state === "queued" || j.state === "running");
      for (const job of left) rows.set(job.id, { ...job, state: "failed", finishedAt: at.toISOString(), error });
      return left.map((j) => j.id);
    },
    async prune(before) {
      for (const job of rows.values()) if (Date.parse(job.createdAt) < before.getTime()) rows.delete(job.id);
    },
  };
}

export function memoryJobKeys(): JobKeys {
  const keys = new Map<string, { hash: string; answer: { status: number; body: unknown } | null }>();
  const of = ({ route, key }: { route: string; key: string }) => `${route} ${key}`;
  return {
    async reserve(request) {
      const held = keys.get(of(request));
      if (!held) return keys.set(of(request), { hash: request.hash, answer: null }), { state: "mine" };
      if (held.hash !== request.hash) return { state: "conflict" };
      return held.answer ? { state: "answered", answer: held.answer } : { state: "pending" };
    },
    record: async (request, answer) => void keys.set(of(request), { ...keys.get(of(request))!, answer }),
    release: async (request) => void keys.delete(of(request)),
  };
}
