// latest.json: the newest beta's DMG (and the newest stable's), which the
// site's /download/beta hands out. Pure; publish-feed.mjs writes it.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { upsertLatest, newer } from './latest.mjs'

const want = JSON.parse(readFileSync(new URL('./fixtures/latest.json', import.meta.url), 'utf8'))
const releases = JSON.parse(readFileSync(new URL('./fixtures/releases.json', import.meta.url), 'utf8')).releases
const entry = (version, build, prerelease, date = '2026-10-18T12:00:00Z') => ({
  version, build, prerelease, date, size: 9_400_000,
  dmgUrl: `https://luna.public.blob.vercel-storage.com/updates/Luna-${version}.dmg`,
})

test('the first beta', () => {
  const { prerelease, ...beta } = entry('0.2.0-beta.1', 65, true)
  assert.deepEqual(upsertLatest(null, entry('0.2.0-beta.1', 65, true)),
    { schema: 1, beta: { ...beta, date: '2026-10-18T12:00:00.000Z' }, stable: null })
})

test('a newer beta replaces it; an older one, a re-run of an old tag, does not', () => {
  let json = upsertLatest(null, entry('0.2.0-beta.2', 70, true))
  assert.equal(upsertLatest(json, entry('0.2.0-beta.3', 72, true)).beta.version, '0.2.0-beta.3')
  assert.equal(upsertLatest(json, entry('0.2.0-beta.1', 65, true)), json, 'unchanged, the same object')
  // Same build: semver decides, a pre-release below its release.
  assert.equal(upsertLatest(json, entry('0.2.0-beta.10', 70, true)).beta.version, '0.2.0-beta.10')
  // The same version again (a re-run of the newest tag) refreshes it.
  assert.equal(upsertLatest(json, { ...entry('0.2.0-beta.2', 70, true), size: 1 }).beta.size, 1)
})

test('a stable sets only stable, never beta', () => {
  const json = upsertLatest(upsertLatest(null, entry('0.2.0-beta.1', 65, true)), entry('0.2.0', 65, false, '2026-10-25T12:00:00Z'))
  assert.equal(json.beta.version, '0.2.0-beta.1')
  assert.equal(json.stable.version, '0.2.0')
  assert.equal(upsertLatest(null, entry('0.2.0', 65, false)).beta, null)
})

test('the fixture is the fixture releases.json, in DMGs', () => {
  let json = null
  for (const r of [...releases].reverse()) json = upsertLatest(json, entry(r.version, r.build, r.prerelease, r.date))
  assert.deepEqual(json, want)
})

test('newer: build first, then semver', () => {
  assert.ok(newer({ version: '0.1.0', build: 70 }, { version: '0.2.0', build: 65 }))
  assert.ok(newer({ version: '0.2.0', build: 65 }, { version: '0.2.0-beta.9', build: 65 }))
  assert.ok(newer({ version: '0.2.0-beta.10', build: 65 }, { version: '0.2.0-beta.9', build: 65 }))
  assert.ok(newer({ version: '1.0.0-beta.1', build: 65 }, { version: '0.9.9', build: 65 }))
  assert.ok(!newer({ version: '0.2.0', build: 65 }, { version: '0.2.0', build: 65 }))
  assert.ok(newer({ version: '0.2.0', build: 1 }, null))
})
