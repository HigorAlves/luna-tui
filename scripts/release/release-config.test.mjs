// release.config.mjs, run through the plugins it names: which commits cut a
// release, that versions need no branch, and the notes' shape. The notes fixture is the
// contract notes.mjs parses (Slice 2), so a preset upgrade that changes the
// format fails here first.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { analyzeCommits } from '@semantic-release/commit-analyzer'
import { generateNotes } from '@semantic-release/release-notes-generator'
import config from '../../release.config.mjs'

const options = (name) => config.plugins.find((p) => [p].flat()[0] === name)[1]
const logger = { log() {}, warn() {}, error() {}, success() {} }
const context = (messages) => ({
  commits: messages.map((message, i) => ({ message, hash: `${i}`.repeat(40).slice(0, 40), committerDate: '2026-10-18T12:00:00Z' })),
  logger,
  cwd: process.cwd(),
  env: {},
  options: { repositoryUrl: 'https://github.com/HigorAlves/luna-tui.git' },
  lastRelease: { gitTag: 'v0.1.1', version: '0.1.1' },
  nextRelease: { gitTag: 'v0.2.0-beta.1', version: '0.2.0-beta.1' },
})
const bump = (m) => analyzeCommits(options('@semantic-release/commit-analyzer'), context([m]))

test('which commits cut a release', async () => {
  assert.equal(await bump('feat(snapping): every size'), 'minor')
  for (const m of ['fix(island): x', 'perf(agents): x', 'refactor: x', 'revert: feat(x): y']) assert.equal(await bump(m), 'patch', m)
  for (const m of ['docs: x', 'chore: x', 'test: x', 'ci: x', 'build: x', 'style: x']) assert.equal(await bump(m), null, m)
  assert.equal(await bump('feat(x): y\n\nBREAKING CHANGE: z'), 'major')
  assert.equal(await bump('fix(x): y\n\nBREAKING: just a word'), 'patch')
})

// A bang in the title is not a major: the squash commit's title is the PR's,
// and its body is blank, so `!` would be a silent 1.0. A major is made only
// on purpose, with a BREAKING CHANGE: footer typed into the squash body.
test('a ! in the header bumps nothing more than its type', async () => {
  assert.equal(await bump('feat(x)!: y'), 'minor')
  assert.equal(await bump('fix!: y'), 'patch')
  assert.equal(await bump('docs(x)!: y'), null)
  assert.equal(await bump('feat(x)!: y\n\nBREAKING CHANGE: z'), 'major', 'the footer still does')
  const notes = await generateNotes(options('@semantic-release/release-notes-generator'), context(['feat(x)!: y']))
  assert.ok(!/BREAKING/.test(notes), notes)
  assert.match(notes, /### 🚀 Features/)
  for (const name of ['@semantic-release/commit-analyzer', '@semantic-release/release-notes-generator']) {
    const pattern = options(name).parserOpts.breakingHeaderPattern
    assert.ok(pattern instanceof RegExp && !pattern.test('feat(x)!: y') && !pattern.test('feat: y'), `${name}: breakingHeaderPattern matches nothing`)
  }
})

// Versions come from the tags alone (cut.mjs): no release branch, and
// nothing in the config that only semantic-release itself would run.
test('only the two plugins cut.mjs runs: no branches, no tag pushed by a plugin', () => {
  assert.equal(config.branches, undefined)
  assert.deepEqual(config.plugins.map((p) => [p].flat()[0]),
    ['@semantic-release/commit-analyzer', '@semantic-release/release-notes-generator'])
  const pkg = JSON.parse(readFileSync(new URL('../../package.json', import.meta.url), 'utf8'))
  for (const name of ['semantic-release', '@semantic-release/exec', '@semantic-release/github']) {
    assert.equal(pkg.devDependencies[name], undefined, `${name} is no longer used`)
  }
  assert.equal(pkg.scripts.release, 'node scripts/release/cut.mjs')
})

test('notes are grouped in Foundry order', async () => {
  const notes = await generateNotes(options('@semantic-release/release-notes-generator'),
    context(['feat(snapping): a (#20)', 'fix(island): b', 'docs: c', 'chore: d']))
  const at = (h) => notes.indexOf(h)
  assert.ok(at('### 🚀 Features') >= 0 && at('### 🚀 Features') < at('### 🐛 Bug Fixes') && at('### 🐛 Bug Fixes') < at('### 📚 Documentation'))
  assert.match(notes, /\*\*snapping:\*\* a/)
  assert.ok(!notes.includes('Miscellaneous'))
  const day = /\(\d{4}-\d{2}-\d{2}\)/g
  const fixture = readFileSync(new URL('./fixtures/notes-0.2.0-beta.1.md', import.meta.url), 'utf8')
  assert.equal(notes.replace(day, '(DATE)'), fixture.replace(day, '(DATE)'))
})

// The root package.json is the whole workspace's: only the release's own
// packages are held to exact versions here.
test('the release tooling is pinned, on Node 24', () => {
  const pkg = JSON.parse(readFileSync(new URL('../../package.json', import.meta.url), 'utf8'))
  const release = ['@semantic-release/commit-analyzer', '@semantic-release/release-notes-generator', '@vercel/blob', 'conventional-changelog-conventionalcommits']
  for (const name of release) assert.match(pkg.devDependencies[name] ?? '', /^\d+\.\d+\.\d+$/, `${name} is pinned exactly`)
  assert.match(pkg.engines.node, /^>=24/)
  assert.equal(pkg.private, true)
})
