// The feed's pure writers: the GitHub release body (Slice 1's fixture is the
// real generateNotes output) into plain sections, a Sparkle appcast item and
// its upsert, and releases.json, which the site's /changelog reads.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { parseNotes, notesMarkdown, SECTIONS, BREAKING } from './notes.mjs'
import { itemXml, upsertItem, itemsOf } from './appcast.mjs'
import { releaseEntry, upsertRelease } from './feed.mjs'
import config from '../../release.config.mjs'

const fixture = readFileSync(new URL('./fixtures/notes-0.2.0-beta.1.md', import.meta.url), 'utf8')
const beta = {
  version: '0.2.0-beta.1', build: 65, minimumSystemVersion: '26.0',
  url: 'https://x.public.blob.vercel-storage.com/updates/Luna-0.2.0-beta.1.zip',
  length: 4_200_000, edSignature: 'c2ln', pubDate: new Date('2026-10-18T12:00:00Z'), prerelease: true,
  notes: '### Features\n\n- a ]]> b', notesLink: 'https://luna-sigma-nine.vercel.app/changelog',
}

test('the release body becomes plain sections', () => {
  const s = parseNotes(fixture)
  assert.deepEqual(s.map((x) => x.id), ['features', 'fixes', 'docs'])
  assert.deepEqual(s[0], { id: 'features', title: 'Features', items: [{ scope: 'snapping', text: 'a (#20)' }] })
  assert.deepEqual(s[1].items, [{ scope: 'island', text: 'b' }])
  assert.deepEqual(s[2].items, [{ text: 'c' }])
  assert.ok(s.flatMap((x) => x.items).every((i) => !i.text.includes('](') && !/[0-9a-f]{7}/.test(i.text)))
  assert.deepEqual(SECTIONS.map((x) => x.id), ['breaking', 'features', 'fixes', 'perf', 'reverts', 'refactor', 'docs'])
  const md = notesMarkdown(s)
  assert.doesNotMatch(md, /\p{Extended_Pictographic}|\]\(/u)
  assert.equal(md, '### Features\n\n- **snapping:** a (#20)\n\n### Bug Fixes\n\n- **island:** b\n\n### Documentation\n\n- c\n')
  const visible = config.plugins.find((p) => [p].flat()[0] === '@semantic-release/release-notes-generator')[1]
    .presetConfig.types.filter((t) => !t.hidden).map((t) => t.section)
  assert.deepEqual(visible, SECTIONS.filter((x) => x !== BREAKING).map((x) => x.heading), 'release.config.mjs and notes.mjs name the same sections')
})

test('breaking changes reach testers, first', () => {
  // The real generateNotes output for a BREAKING CHANGE footer (preset 9.3.1): its own
  // heading, before Features, with a note that can run over several lines.
  const body = '## [1.0.0-beta.1](https://github.com/o/r/compare/v0.1.1...v1.0.0-beta.1) (2026-11-01)\n\n'
    + '### ⚠ BREAKING CHANGES\n\n* settings reset\n* **island:** the old island is gone.\nSettings move to General.\n\n'
    + '### 🚀 Features\n\n* plain [#3](https://github.com/o/r/issues/3) ([abc1234](https://github.com/o/r/commit/abc1234)), closes [#4](https://github.com/o/r/issues/4)\n\n'
    + '### 🧹 Something New\n\n* dropped\n'
  const s = parseNotes(body)
  assert.deepEqual(s, [
    { id: 'breaking', title: 'Breaking Changes', items: [{ text: 'settings reset' }, { scope: 'island', text: 'the old island is gone. Settings move to General.' }] },
    { id: 'features', title: 'Features', items: [{ text: 'plain #3, closes #4' }] },
  ])
  assert.equal(notesMarkdown(s), '### Breaking Changes\n\n- settings reset\n- **island:** the old island is gone. Settings move to General.\n\n### Features\n\n- plain #3, closes #4\n')
  assert.equal(parseNotes('### BREAKING CHANGES\n\n* x\n')[0].id, 'breaking', 'a heading without the emoji too')
  const entry = releaseEntry({ version: '1.0.0-beta.1', tag: 'v1.0.0-beta.1', date: '2026-11-01', prerelease: true, build: 80, sections: s })
  assert.equal(entry.sections[0].id, 'breaking', 'releases.json keeps it first for /changelog')
  assert.deepEqual(parseNotes(''), [])
})

test('a Sparkle item, beta and stable', () => {
  const x = itemXml(beta)
  for (const part of ['<sparkle:version>65</sparkle:version>', '<sparkle:shortVersionString>0.2.0-beta.1</sparkle:shortVersionString>',
    '<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>', '<sparkle:channel>beta</sparkle:channel>',
    `url="${beta.url}"`, 'sparkle:edSignature="c2ln"', 'length="4200000"', 'type="application/octet-stream"',
    'sparkle:format="markdown"', `<sparkle:fullReleaseNotesLink>${beta.notesLink}</sparkle:fullReleaseNotesLink>`,
    '<pubDate>Sun, 18 Oct 2026 12:00:00 GMT</pubDate>']) assert.ok(x.includes(part), part)
  assert.ok(!x.includes('a ]]> b'))
  assert.ok(x.includes('a ]]]]><![CDATA[> b'))
  assert.ok(!itemXml({ ...beta, version: '0.2.0', prerelease: false }).includes('sparkle:channel'))
  assert.ok(itemXml({ ...beta, url: 'https://x/a?b=1&c="2"' }).includes('url="https://x/a?b=1&amp;c=&quot;2&quot;"'))
})

test('upserting keeps one item per version, newest first', () => {
  let feed = upsertItem(null, beta)
  assert.match(feed, /^<\?xml version="1\.0" encoding="utf-8"\?>/)
  assert.match(feed, /<rss version="2\.0" xmlns:sparkle="http:\/\/www\.andymatuschak\.org\/xml-namespaces\/sparkle">/)
  assert.match(feed, /<channel>\s*<title>Luna<\/title>/)
  feed = upsertItem(feed, { ...beta, edSignature: 'bmV3' })
  feed = upsertItem(feed, { ...beta, version: '0.2.0', prerelease: false })
  feed = upsertItem(feed, { ...beta, version: '0.2.0-beta.2', build: 70 })
  assert.deepEqual(itemsOf(feed).map((i) => i.shortVersion), ['0.2.0-beta.2', '0.2.0', '0.2.0-beta.1'])
  assert.deepEqual(itemsOf(feed).map((i) => i.build), [70, 65, 65])
  const first = itemsOf(feed).find((i) => i.shortVersion === '0.2.0-beta.1').xml
  assert.ok(first.includes('"bmV3"') && !first.includes('"c2ln"'), 'the second upsert replaced the first')
  assert.equal(upsertItem(feed, { ...beta, version: '0.2.0-beta.2', build: 70 }), feed)
})

test('releases.json', () => {
  const want = JSON.parse(readFileSync(new URL('./fixtures/releases.json', import.meta.url), 'utf8'))
  let json = null
  for (const r of [...want.releases].reverse()) json = upsertRelease(json, r)
  assert.deepEqual(json, want)
  assert.equal(upsertRelease(json, want.releases[0]).releases.length, 2)
  assert.deepEqual(upsertRelease(null, want.releases[1]), { schema: 1, releases: [want.releases[1]] })
  const entry = releaseEntry({ version: '0.2.0-beta.1', tag: 'v0.2.0-beta.1', date: new Date('2026-10-18T12:00:00Z'), prerelease: true, build: 65, sections: parseNotes(fixture) })
  assert.deepEqual(entry, want.releases[1])
})
