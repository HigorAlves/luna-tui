// cut.mjs: which version a beta or a stable gets, from tags alone, and the
// CLI on a real repository (a dry run: nothing is pushed or published).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { compare, inc, latest, nextBeta, outputs, parse, planStable } from './cut.mjs'

test('a release tag is vX.Y.Z or vX.Y.Z-beta.N; nothing else', () => {
  assert.deepEqual(parse('v0.2.0-beta.17'), { version: '0.2.0-beta.17', base: '0.2.0', beta: 17, tag: 'v0.2.0-beta.17' })
  assert.deepEqual(parse('v1.0.0'), { version: '1.0.0', base: '1.0.0', beta: null, tag: 'v1.0.0' })
  for (const t of ['0.2.0', 'v0.2', 'v0.2.0-rc.1', 'v0.2.0-beta', 'main', '', undefined]) assert.equal(parse(t), null, String(t))
})

test('versions order as semver does, a beta before its stable', () => {
  const order = ['v0.1.1', 'v0.2.0-beta.2', 'v0.2.0-beta.10', 'v0.2.0', 'v0.2.1-beta.1', 'v0.10.0'].map(parse)
  for (let i = 1; i < order.length; i++) assert.ok(compare(order[i - 1], order[i]) < 0, `${order[i - 1].tag} < ${order[i].tag}`)
  assert.equal(inc('0.2.0', 'patch'), '0.2.1')
  assert.equal(inc('0.2.3', 'minor'), '0.3.0')
  assert.equal(inc('0.2.3', 'major'), '1.0.0')
  assert.equal(latest(['v0.1.1', 'v0.2.0-beta.3', 'nonsense'].map(parse).filter(Boolean)).tag, 'v0.2.0-beta.3')
  assert.equal(latest([]), null)
})

// semantic-release's rule for a pre-release branch, kept: the next beta of
// the version under way, unless the last stable bumped by the commits since
// the last release is higher, which then starts at beta.1.
test('the next beta', () => {
  const tags = ['v0.1.1', 'v0.2.0-beta.1', 'v0.2.0-beta.17']
  assert.equal(nextBeta({ tags, bump: 'patch' }), '0.2.0-beta.18')
  assert.equal(nextBeta({ tags, bump: 'minor' }), '0.2.0-beta.18', 'a feat while 0.2.0 betas are out stays on 0.2.0')
  assert.equal(nextBeta({ tags, bump: 'major' }), '1.0.0-beta.1', 'a BREAKING CHANGE footer starts 1.0.0')
  assert.equal(nextBeta({ tags: ['v0.1.1'], bump: 'minor' }), '0.2.0-beta.1', 'the first beta after the seed')
  assert.equal(nextBeta({ tags: ['v0.1.1', 'v0.2.0-beta.4', 'v0.2.0'], bump: 'patch' }), '0.2.1-beta.1', 'after a stable')
  assert.equal(nextBeta({ tags: ['v0.2.0', 'v0.2.1-beta.2'], bump: 'minor' }), '0.3.0-beta.1', 'a feat outgrows patch betas')
  assert.equal(nextBeta({ tags, bump: null }), null, 'nothing that releases: no beta')
  assert.equal(nextBeta({ tags: [], bump: 'minor' }), null, 'no seed tag: no beta')
})

const tags = ['v0.1.1', 'v0.2.0-beta.1', 'v0.2.0-beta.2', 'v0.2.0-beta.3']
const shas = { 'v0.2.0-beta.3': 'c3', 'v0.2.0-beta.2': 'c2' }
const ok = { tags, shas, onMain: () => true, head: 'h0', sinceStable: 'minor' }

test('a stable from a beta: the latest by default, or the one named', () => {
  assert.deepEqual(planStable({ ...ok, from: '' }), { version: '0.2.0', tag: 'v0.2.0', sha: 'c3', from: 'v0.2.0-beta.3' })
  assert.deepEqual(planStable({ ...ok, from: 'v0.2.0-beta.2' }), { version: '0.2.0', tag: 'v0.2.0', sha: 'c2', from: 'v0.2.0-beta.2' })
})

test('a stable from main: its version from the commits since the last stable', () => {
  assert.deepEqual(planStable({ ...ok, from: 'main' }), { version: '0.2.0', tag: 'v0.2.0', sha: 'h0', from: 'main' })
  assert.deepEqual(planStable({ ...ok, tags: ['v0.2.0', 'v0.3.0-beta.1'], from: 'main', sinceStable: 'patch' }),
    { version: '0.2.1', tag: 'v0.2.1', sha: 'h0', from: 'main' }, 'a fix shipped ahead of the 0.3.0 betas')
})

test('every other stable is refused, with the reason', () => {
  for (const [input, reason] of [
    [{ ...ok, from: 'v0.2.0' }, /not a beta tag/],
    [{ ...ok, from: 'v0.2.0-rc.1' }, /not a beta tag/],
    [{ ...ok, from: 'v0.2.0-beta.9' }, /no tag v0\.2\.0-beta\.9/],
    [{ ...ok, from: 'v0.2.0-beta.2', onMain: () => false }, /not on main/],
    [{ ...ok, tags: [...tags, 'v0.2.0'], from: '' }, /v0\.2\.0 already exists/],
    [{ ...ok, tags: ['v0.1.1', 'v0.2.0-beta.1', 'v0.3.0'], shas: { 'v0.2.0-beta.1': 'c1' }, from: 'v0.2.0-beta.1' }, /older than v0\.3\.0/],
    [{ ...ok, tags: ['v0.1.1', 'v0.2.0'], from: '' }, /no beta since v0\.2\.0/],
    [{ ...ok, from: 'main', sinceStable: null }, /nothing to release since v0\.1\.1/],
    [{ ...ok, tags: [], from: 'main' }, /no release tag yet/],
  ]) {
    const plan = planStable(input)
    assert.equal(plan.version, undefined, JSON.stringify(input))
    assert.match(plan.reason, reason, JSON.stringify(input))
  }
})

test('the build job hears the version, the tag and whether it is a beta', () => {
  assert.deepEqual(outputs('0.2.0-beta.3', 'v0.2.0-beta.3'), ['version=0.2.0-beta.3', 'tag=v0.2.0-beta.3', 'prerelease=true'])
  assert.deepEqual(outputs('0.2.0', 'v0.2.0'), ['version=0.2.0', 'tag=v0.2.0', 'prerelease=false'])
})

/** A repository with the seed, some betas and commits, on main, its origin/main the same. */
function repo() {
  const dir = mkdtempSync(join(tmpdir(), 'cut-'))
  const env = { PATH: process.env.PATH, HOME: dir, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1',
    GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t' }
  const git = (...args) => {
    const r = spawnSync('git', args, { cwd: dir, encoding: 'utf8', env })
    assert.equal(r.status, 0, r.stderr)
    return r.stdout.trim()
  }
  // Each commit changes a file: under apple/ (the app) unless the test names another path.
  const commit = (m, path = 'apple/app.txt') => {
    mkdirSync(dirname(join(dir, path)), { recursive: true })
    appendFileSync(join(dir, path), `${m}\n`)
    git('add', '-A'); git('commit', '-q', '-m', m)
    return git('rev-parse', 'HEAD')
  }
  git('init', '-q', '-b', 'main')
  git('remote', 'add', 'origin', 'https://github.com/HigorAlves/luna-tui.git')
  return { dir, env, git, commit }
}

const cli = (r, args) => {
  const out = join(r.dir, `out-${Math.random()}`)
  writeFileSync(out, '')
  const p = spawnSync('node', [join(process.cwd(), 'scripts/release/cut.mjs'), ...args],
    { cwd: r.dir, encoding: 'utf8', env: { ...r.env, GITHUB_OUTPUT: out, GITHUB_STEP_SUMMARY: join(r.dir, 'summary') } })
  return { ...p, out: readFileSync(out, 'utf8') }
}

test('the CLI, dry run: the next beta, its notes, and nothing written', () => {
  const r = repo()
  r.commit('chore: seed'); r.git('tag', 'v0.1.1')
  r.commit('feat(island): a'); r.git('tag', 'v0.2.0-beta.1')
  r.commit('fix(board): b (#7)')
  const head = r.commit('docs: c')
  r.git('update-ref', 'refs/remotes/origin/main', head)
  const p = cli(r, ['beta', '--dry-run'])
  assert.equal(p.status, 0, p.stderr)
  assert.match(p.stdout, /^luna-next-version=0\.2\.0-beta\.2$/m)
  assert.match(p.stdout, /### 🐛 Bug Fixes\n\n\* \*\*board:\*\* b/)
  assert.match(p.stdout, /compare\/v0\.2\.0-beta\.1\.\.\.v0\.2\.0-beta\.2/, 'notes since the last release')
  assert.equal(p.out, '', 'a dry run hands the build nothing')
  assert.equal(r.git('tag', '-l', 'v0.2.0-beta.2'), '', 'and makes no tag')
})

// The repository also holds the machine, the factory and the TUI: their
// commits cut no app release and stay out of its notes.
test('the CLI counts only the app\'s commits', () => {
  const r = repo()
  r.commit('chore: seed'); r.git('tag', 'v0.1.1')
  r.commit('feat(island): a'); r.git('tag', 'v0.2.0-beta.1')
  let head = r.commit('feat(machine): not the app', 'apps/machine/x.ts')
  r.git('update-ref', 'refs/remotes/origin/main', head)
  const none = cli(r, ['beta', '--dry-run'])
  assert.equal(none.status, 0, none.stderr)
  assert.match(none.stdout, /No release due/)
  r.commit('fix(mod): the mod', 'tools/plugins/luna/hooks/register.js')
  head = r.commit('fix(island): b')
  r.git('update-ref', 'refs/remotes/origin/main', head)
  const p = cli(r, ['beta', '--dry-run'])
  assert.equal(p.status, 0, p.stderr)
  assert.match(p.stdout, /^luna-next-version=0\.2\.0-beta\.2$/m)
  assert.match(p.stdout, /\*\*island:\*\* b/)
  assert.match(p.stdout, /\*\*mod:\*\* the mod/)
  assert.doesNotMatch(p.stdout, /not the app/)
})

test('the CLI, dry run: a stable from the latest beta and from main', () => {
  const r = repo()
  r.commit('chore: seed'); r.git('tag', 'v0.1.1')
  r.commit('feat(island): a'); r.git('tag', 'v0.2.0-beta.1')
  const head = r.commit('fix(board): b')
  r.git('update-ref', 'refs/remotes/origin/main', head)
  const beta = cli(r, ['stable', '--dry-run'])
  assert.equal(beta.status, 0, beta.stderr)
  assert.match(beta.stdout, /^luna-next-version=0\.2\.0$/m)
  assert.match(beta.stdout, /v0\.2\.0-beta\.1 → v0\.2\.0/)
  assert.match(beta.stdout, /compare\/v0\.1\.1\.\.\.v0\.2\.0/, 'a stable\'s notes run from the last stable')
  const main = cli(r, ['stable', '--from', 'main', '--dry-run'])
  assert.equal(main.status, 0, main.stderr)
  assert.match(main.stdout, /^luna-next-version=0\.2\.0$/m)
  assert.match(main.stdout, /main → v0\.2\.0/)
})

test('the CLI refuses, with a reason and no output', () => {
  const r = repo()
  const head = r.commit('feat: before any tag')
  r.git('update-ref', 'refs/remotes/origin/main', head)
  const none = cli(r, ['beta', '--dry-run'])
  assert.equal(none.status, 0, 'no seed tag yet: said, not failed')
  assert.match(none.stdout, /No release yet/)
  assert.equal(none.out, '')
  r.git('tag', 'v0.1.1')
  const nothing = cli(r, ['beta', '--dry-run'])
  assert.equal(nothing.status, 0)
  assert.match(nothing.stdout, /No release due/)
  for (const args of [['stable', '--from', 'main; rm -rf /'], ['rc'], []]) {
    const p = cli(r, args)
    assert.notEqual(p.status, 0, args.join(' '))
    assert.equal(p.out, '', args.join(' '))
  }
})
