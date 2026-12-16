// publish-feed.mjs puts the signed zip, appcast.xml and releases.json on
// Vercel Blob. A fake client stands in for @vercel/blob: no test calls Vercel.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { BlobNotFoundError } from '@vercel/blob'
import { publish, parseReleaseEnv, summaryLines } from './publish-feed.mjs'
import { itemsOf, upsertItem } from './appcast.mjs'

const STORE = 'https://x.public.blob.vercel-storage.com'
const fixture = readFileSync(new URL('./fixtures/notes-0.2.0-beta.1.md', import.meta.url), 'utf8')
const release = {
  version: '0.2.0-beta.1', tag: 'v0.2.0-beta.1', build: 65, zipPath: '/tmp/Luna-0.2.0-beta.1.zip',
  length: 4_200_000, edSignature: 'c2ln', minimumSystemVersion: '26.0', prerelease: true,
  publishedAt: '2026-10-18T12:00:00Z', body: fixture, dmgPath: '/tmp/Luna-0.2.0-beta.1.dmg', dmgLength: 9_400_000,
}

/** Records every put and copy; `head` answers from `files` ({ pathname: { body, etag, size } }). */
function fakeBlob(files = {}) {
  const puts = [], copies = []
  return {
    puts,
    copies,
    async put(pathname, body, opts) {
      puts.push({ pathname, body, opts })
      return { url: `${STORE}/${pathname}`, pathname }
    },
    async copy(from, pathname, opts) {
      copies.push({ from, pathname, opts })
      return { url: `${STORE}/${pathname}`, pathname }
    },
    async head(pathname) {
      if (!files[pathname]) throw new BlobNotFoundError()
      return { url: `${STORE}/${pathname}`, pathname, etag: files[pathname].etag, size: files[pathname].size ?? 0 }
    },
    fetch: async (url) => {
      const path = new URL(url).pathname.slice(1)
      assert.match(url, /\?t=\d+$/, 'reads bust the CDN cache')
      return files[path] ? { ok: true, text: async () => files[path].body } : { ok: false, status: 404 }
    },
  }
}

const run = (blob, r = release) => publish({ blob, fetch: blob.fetch, release: r, env: { BLOB_READ_WRITE_TOKEN: 'tok' }, open: (path) => ({ stream: path }) })
const paths = (blob) => blob.puts.map((p) => p.pathname)
const putOf = (blob, pathname) => blob.puts.find((p) => p.pathname === pathname)

test('a first beta puts the zip, its DMG twice, the appcast, releases.json, then latest.json', async () => {
  const blob = fakeBlob()
  const out = await run(blob)
  assert.deepEqual(paths(blob), ['updates/Luna-0.2.0-beta.1.zip', 'updates/Luna-0.2.0-beta.1.dmg', 'updates/Luna-beta.dmg',
    'updates/appcast.xml', 'updates/releases.json', 'updates/latest.json'])
  const [zip, dmg, betaDmg, appcast, releases, latest] = blob.puts
  assert.deepEqual(zip.body, { stream: release.zipPath }, 'the zip goes up as a stream of its file')
  assert.deepEqual(zip.opts, { access: 'public', addRandomSuffix: false, allowOverwrite: true, contentType: 'application/zip', token: 'tok' })
  assert.deepEqual(dmg.body, { stream: release.dmgPath })
  assert.deepEqual(dmg.opts, { access: 'public', addRandomSuffix: false, allowOverwrite: true, contentType: 'application/x-apple-diskimage', token: 'tok' })
  assert.deepEqual(betaDmg.body, { stream: release.dmgPath }, 'a second put of the same file, not copy()')
  assert.deepEqual(betaDmg.opts, { ...dmg.opts, cacheControlMaxAge: 60 })
  for (const [put, type] of [[appcast, 'application/xml'], [releases, 'application/json'], [latest, 'application/json']]) {
    assert.deepEqual(put.opts, { access: 'public', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60, contentType: type, token: 'tok' })
  }
  assert.deepEqual(JSON.parse(latest.body), { schema: 1, stable: null, beta: {
    version: '0.2.0-beta.1', build: 65, dmgUrl: `${STORE}/updates/Luna-0.2.0-beta.1.dmg`, size: 9_400_000, date: '2026-10-18T12:00:00.000Z' } },
    'latest.json names the versioned DMG, never the latest-beta copy')
  assert.equal(out.dmgUrl, `${STORE}/updates/Luna-0.2.0-beta.1.dmg`)
  const [item] = itemsOf(appcast.body)
  assert.equal(item.shortVersion, '0.2.0-beta.1')
  assert.ok(item.xml.includes(`url="${STORE}/updates/Luna-0.2.0-beta.1.zip"`), 'the enclosure is the URL the zip put returned')
  assert.ok(item.xml.includes('length="4200000"') && item.xml.includes('sparkle:edSignature="c2ln"'))
  assert.ok(item.xml.includes('- **snapping:** a (#20)') && !item.xml.includes('🚀'), 'plain notes')
  const json = JSON.parse(releases.body)
  assert.equal(json.releases[0].version, '0.2.0-beta.1')
  assert.deepEqual(json.releases[0].sections.map((s) => s.id), ['features', 'fixes', 'docs'])
})

test('an existing feed is read, upserted, and written only over the copy read', async () => {
  const old = { ...release, version: '0.1.9-beta.1', build: 60, edSignature: 'b2xk' }
  const blob = fakeBlob({
    'updates/appcast.xml': { body: upsertItem(null, { ...old, url: `${STORE}/updates/Luna-0.1.9-beta.1.zip`, pubDate: old.publishedAt }), etag: '"a1"' },
    'updates/releases.json': { body: JSON.stringify({ schema: 1, releases: [{ version: '0.1.9-beta.1', tag: 'v0.1.9-beta.1', date: '2026-10-01T00:00:00.000Z', prerelease: true, build: 60, sections: [] }] }), etag: '"r1"' },
  })
  await run(blob)
  const appcast = putOf(blob, 'updates/appcast.xml'), releases = putOf(blob, 'updates/releases.json')
  assert.equal(appcast.opts.ifMatch, '"a1"')
  assert.equal(releases.opts.ifMatch, '"r1"')
  assert.equal(putOf(blob, 'updates/latest.json').opts.ifMatch, undefined, 'none read, none matched')
  assert.deepEqual(itemsOf(appcast.body).map((i) => i.shortVersion), ['0.2.0-beta.1', '0.1.9-beta.1'])
  assert.deepEqual(JSON.parse(releases.body).releases.map((r) => r.version), ['0.2.0-beta.1', '0.1.9-beta.1'])
  assert.equal(blob.puts[0].opts.ifMatch, undefined)
})

test('a feed that is there but cannot be read stops the publish, never overwritten', async () => {
  const blob = fakeBlob({ 'updates/appcast.xml': { body: 'x', etag: '"a1"' } })
  blob.fetch = async () => ({ ok: false, status: 503 })
  await assert.rejects(publish({ blob, fetch: blob.fetch, release, env: { BLOB_READ_WRITE_TOKEN: 'tok' }, open: (path) => ({ stream: path }) }), /503/)
  assert.ok(!blob.puts.some((p) => p.pathname === 'updates/appcast.xml'))
})

test('latest.json is upserted over the copy read', async () => {
  const blob = fakeBlob({ 'updates/latest.json': { etag: '"l1"', body: JSON.stringify({ schema: 1, stable: null,
    beta: { version: '0.1.9-beta.1', build: 60, dmgUrl: `${STORE}/updates/Luna-0.1.9-beta.1.dmg`, size: 1, date: '2026-10-01T00:00:00.000Z' } }) } })
  await run(blob)
  const latest = putOf(blob, 'updates/latest.json')
  assert.equal(latest.opts.ifMatch, '"l1"')
  assert.equal(JSON.parse(latest.body).beta.version, '0.2.0-beta.1')
})

test('a re-run of an older beta never replaces the latest-beta copy', async () => {
  const blob = fakeBlob({ 'updates/latest.json': { etag: '"l1"', body: JSON.stringify({ schema: 1, stable: null,
    beta: { version: '0.2.0-beta.2', build: 70, dmgUrl: `${STORE}/updates/Luna-0.2.0-beta.2.dmg`, size: 1, date: '2026-10-20T00:00:00.000Z' } }) } })
  await run(blob)
  assert.ok(paths(blob).includes('updates/Luna-0.2.0-beta.1.dmg'))
  assert.ok(!paths(blob).includes('updates/Luna-beta.dmg'))
  assert.ok(!paths(blob).includes('updates/latest.json'), 'nothing in it changed')
})

test('a promoted stable puts its DMG and latest.stable, but no latest-beta copy', async () => {
  const blob = fakeBlob()
  await run(blob, { ...release, version: '0.2.0', tag: 'v0.2.0', prerelease: false, dmgPath: '/tmp/Luna-0.2.0.dmg' })
  assert.deepEqual(paths(blob), ['updates/Luna-0.2.0.zip', 'updates/Luna-0.2.0.dmg', 'updates/appcast.xml', 'updates/releases.json', 'updates/latest.json'])
  const latest = JSON.parse(putOf(blob, 'updates/latest.json').body)
  assert.equal(latest.beta, null)
  assert.equal(latest.stable.dmgUrl, `${STORE}/updates/Luna-0.2.0.dmg`)
})

test('a release env without a DMG, from an old run, leaves the DMGs and latest.json alone', async () => {
  const blob = fakeBlob()
  const out = await run(blob, { ...release, dmgPath: undefined, dmgLength: undefined })
  assert.deepEqual(paths(blob), ['updates/Luna-0.2.0-beta.1.zip', 'updates/appcast.xml', 'updates/releases.json'])
  assert.equal(out.dmgUrl, null)
  assert.match(out.notes.join('\n'), /No DMG in this release env/)
})

// A re-run of a tag rebuilds the zip: new bytes, a new signature. The
// versioned URL is cached for a month, so a copy fetched before would fail
// the new signature ("improperly signed"). A zip the feed already lists is
// kept, with its item's signature and length (self-review Q1).
const listedFeed = (r = release) => upsertItem(null, { ...r, url: `${STORE}/updates/Luna-${r.version}.zip`, pubDate: r.publishedAt,
  edSignature: 'b2xkc2ln', length: 4_100_000, notesLink: 'x' })

test('a zip already on Blob, and in the feed, is kept with its signature and length', async () => {
  const blob = fakeBlob({
    'updates/Luna-0.2.0-beta.1.zip': { etag: '"z1"', size: 4_100_000 },
    'updates/appcast.xml': { body: listedFeed(), etag: '"a1"' },
  })
  const out = await run(blob, { ...release, edSignature: 'bmV3', length: 4_200_000 })
  assert.ok(!paths(blob).includes('updates/Luna-0.2.0-beta.1.zip'), 'no second put of the versioned zip')
  const [item] = itemsOf(putOf(blob, 'updates/appcast.xml').body)
  assert.ok(item.xml.includes('sparkle:edSignature="b2xkc2ln"') && item.xml.includes('length="4100000"'), item.xml)
  assert.ok(!item.xml.includes('bmV3'), 'never the re-run\'s signature')
  assert.ok(item.xml.includes(`url="${STORE}/updates/Luna-0.2.0-beta.1.zip"`))
  assert.equal(out.zipUrl, `${STORE}/updates/Luna-0.2.0-beta.1.zip`)
  assert.match(out.notes.join('\n'), /Luna-0\.2\.0-beta\.1\.zip was already on Blob: kept/)
})

test('a zip on Blob that no feed item names is replaced, with the new signature', async () => {
  const blob = fakeBlob({ 'updates/Luna-0.2.0-beta.1.zip': { etag: '"z1"', size: 1 } })
  await run(blob, { ...release, edSignature: 'bmV3' })
  assert.ok(paths(blob).includes('updates/Luna-0.2.0-beta.1.zip'), 'no item, so no one has it from the feed')
  const [item] = itemsOf(putOf(blob, 'updates/appcast.xml').body)
  assert.ok(item.xml.includes('sparkle:edSignature="bmV3"') && item.xml.includes('length="4200000"'))
})

test('a DMG already on Blob is kept, its size in latest.json, the latest-beta copy copied from it', async () => {
  const blob = fakeBlob({ 'updates/Luna-0.2.0-beta.1.dmg': { etag: '"d1"', size: 9_300_000 } })
  const out = await run(blob)
  assert.ok(!paths(blob).includes('updates/Luna-0.2.0-beta.1.dmg'), 'no second put of the versioned DMG')
  assert.ok(!paths(blob).includes('updates/Luna-beta.dmg'), 'never the re-run\'s bytes under the latest-beta name')
  assert.deepEqual(blob.copies, [{ from: `${STORE}/updates/Luna-0.2.0-beta.1.dmg`, pathname: 'updates/Luna-beta.dmg',
    opts: { access: 'public', addRandomSuffix: false, allowOverwrite: true, contentType: 'application/x-apple-diskimage', token: 'tok', cacheControlMaxAge: 60 } }])
  const latest = JSON.parse(putOf(blob, 'updates/latest.json').body)
  assert.equal(latest.beta.size, 9_300_000, 'the size of the DMG people get')
  assert.equal(latest.beta.dmgUrl, `${STORE}/updates/Luna-0.2.0-beta.1.dmg`)
  assert.equal(out.dmgUrl, `${STORE}/updates/Luna-0.2.0-beta.1.dmg`)
  assert.match(out.notes.join('\n'), /Luna-0\.2\.0-beta\.1\.dmg was already on Blob: kept/)
})

test('a full re-run of a published tag writes no download again', async () => {
  const latest = { schema: 1, stable: null, beta: { version: '0.2.0-beta.1', build: 65, dmgUrl: `${STORE}/updates/Luna-0.2.0-beta.1.dmg`, size: 9_300_000, date: '2026-10-18T12:00:00.000Z' } }
  const blob = fakeBlob({
    'updates/Luna-0.2.0-beta.1.zip': { etag: '"z1"', size: 4_100_000 },
    'updates/Luna-0.2.0-beta.1.dmg': { etag: '"d1"', size: 9_300_000 },
    'updates/appcast.xml': { body: listedFeed(), etag: '"a1"' },
    'updates/latest.json': { body: JSON.stringify(latest), etag: '"l1"' },
  })
  await run(blob, { ...release, edSignature: 'bmV3' })
  assert.deepEqual(paths(blob).filter((p) => /\.(zip|dmg)$/.test(p)), [], 'no zip or DMG put again: only the living files, upserted')
  for (const c of blob.copies) assert.equal(c.from, `${STORE}/updates/Luna-0.2.0-beta.1.dmg`, 'the latest-beta copy, of the kept DMG')
  assert.ok(itemsOf(putOf(blob, 'updates/appcast.xml').body)[0].xml.includes('sparkle:edSignature="b2xkc2ln"'))
})

test('release.env is KEY=value lines', () => {
  assert.deepEqual(parseReleaseEnv('VERSION=0.2.0-beta.1\nBUILD=65\n\nZIP=/a b/Luna.zip\n'), { VERSION: '0.2.0-beta.1', BUILD: '65', ZIP: '/a b/Luna.zip' })
})

function cli(env, files = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'publish-feed-'))
  const summary = join(dir, 'summary.md')
  writeFileSync(summary, '')
  for (const [name, text] of Object.entries(files)) writeFileSync(join(dir, name), text)
  const r = spawnSync(process.execPath, ['scripts/release/publish-feed.mjs', '--release-env', join(dir, 'release.env'), '--github-release', join(dir, 'release.json')],
    { encoding: 'utf8', env: { PATH: process.env.PATH, GITHUB_STEP_SUMMARY: summary, ...env } })
  return { ...r, summary: readFileSync(summary, 'utf8') }
}

test('with no Blob token the CLI skips, and says so', () => {
  const r = cli({})
  assert.equal(r.status, 0, r.stderr)
  assert.match(r.stdout, /^::notice::Feed not published: BLOB_READ_WRITE_TOKEN is not set/m)
  assert.match(r.summary, /Feed not published: BLOB_READ_WRITE_TOKEN is not set/)
})

test('with no Sparkle signature the CLI skips, with its own reason', () => {
  const r = cli({ BLOB_READ_WRITE_TOKEN: 'tok' }, {
    'release.env': 'VERSION=0.2.0-beta.1\nBUILD=65\nZIP=/nowhere.zip\nMIN_SYSTEM=26.0\n',
    'release.json': JSON.stringify({ body: fixture, publishedAt: release.publishedAt, isPrerelease: true, tagName: release.tag }),
  })
  assert.equal(r.status, 0, r.stderr)
  assert.match(r.stdout, /^::notice::Feed not published: the zip has no Sparkle signature/m)
  assert.match(r.summary, /Feed not published: the zip has no Sparkle signature/)
})

test('@vercel/blob is pinned exactly', () => {
  const pkg = JSON.parse(readFileSync(new URL('../../package.json', import.meta.url), 'utf8'))
  assert.equal(pkg.devDependencies['@vercel/blob'], '2.8.2')
})

test('the step summary names the DMG and the download page', () => {
  const lines = summaryLines(release, { zipUrl: 'z', appcastUrl: 'a', dmgUrl: `${STORE}/updates/Luna-0.2.0-beta.1.dmg`, notes: [] })
  assert.ok(lines.some((l) => l.includes(`${STORE}/updates/Luna-0.2.0-beta.1.dmg`) && l.includes('https://luna-sigma-nine.vercel.app/download/beta')))
  assert.ok(!summaryLines(release, { zipUrl: 'z', appcastUrl: 'a', dmgUrl: null, notes: ['n'] }).some((l) => l.includes('download/beta')))
})
