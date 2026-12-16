// PR titles are the squash commit's subject, so they decide whether a merge
// cuts a beta and how it reads in the notes: pr-title.mjs holds them to
// Conventional Commits with a lowercase kebab scope.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { check, GUIDE, TYPES } from './pr-title.mjs'
import config from '../../release.config.mjs'

test('accepted titles', () => {
  for (const title of [
    'feat(snapping): Snapping 2 — every size',
    'fix(island): x',
    'docs: x',
    'revert: feat(x): y',
    'chore(deps): x',
    'perf(agents): draw on the engine clock (#13)',
  ]) assert.deepEqual(check(title), { ok: true, reason: null }, title)
})

test('rejected titles say why', () => {
  for (const [title, reason] of [
    ['Settings: fold Sound', /no Conventional Commit type/],
    ['feat(Snapping): x', /scope "Snapping" must be lowercase/],
    ['feature: x', /unknown type "feature"/],
    ['feat:x', /a space after the colon/],
    ['feat(x): ', /empty subject/],
    ['feat(agents)!: x', /no "!".*BREAKING CHANGE:/],
    ['fix!: x', /no "!"/],
    ['', /no Conventional Commit type/],
  ]) {
    const r = check(title)
    assert.equal(r.ok, false, title)
    assert.match(r.reason, reason, title)
  }
})

test('the types are the ones release.config.mjs knows', () => {
  assert.deepEqual(TYPES, ['feat', 'fix', 'perf', 'refactor', 'revert', 'docs', 'chore', 'test', 'ci', 'build', 'style'])
  const rules = config.plugins.find((p) => [p].flat()[0] === '@semantic-release/commit-analyzer')[1].releaseRules
  assert.deepEqual([...TYPES].sort(), rules.filter((r) => r.type).map((r) => r.type).sort())
})

const cli = (title) =>
  spawnSync(process.execPath, [new URL('./pr-title.mjs', import.meta.url).pathname], {
    encoding: 'utf8',
    env: { PATH: process.env.PATH, ...(title === undefined ? {} : { PR_TITLE: title }) },
  })

test('the CLI reads PR_TITLE and names the types and the guide when it fails', () => {
  assert.equal(cli('fix(island): x').status, 0)
  const r = cli('Settings: fold Sound')
  assert.equal(r.status, 1)
  for (const type of TYPES) assert.ok(r.stderr.includes(type), type)
  assert.match(r.stderr, /docs\/notch\/RELEASING\.md/)
  assert.equal(cli(undefined).status, 1)
})

// The failing check sends people to the guide: it must be a file on main, and
// the anchor one of its headings (GitHub's slug: lowercase, spaces to dashes).
test('the guide link resolves to docs/notch/RELEASING.md and its PR titles section', () => {
  const m = GUIDE.match(/^https:\/\/github\.com\/HigorAlves\/luna-tui\/blob\/main\/(?<path>[^#]+)#(?<anchor>[a-z0-9-]+)$/)
  assert.ok(m, GUIDE)
  assert.equal(m.groups.path, 'docs/notch/RELEASING.md')
  const file = new URL(`../../${m.groups.path}`, import.meta.url)
  assert.ok(existsSync(file), `${m.groups.path} exists`)
  const slugs = readFileSync(file, 'utf8').split('\n').filter((l) => /^#{2,3} /.test(l))
    .map((l) => l.replace(/^#+ /, '').trim().toLowerCase().replace(/[^a-z0-9 -]/g, '').replace(/ /g, '-'))
  assert.ok(slugs.includes(m.groups.anchor), `#${m.groups.anchor} is a heading of ${m.groups.path}`)
})
