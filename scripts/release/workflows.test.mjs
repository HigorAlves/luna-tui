// The workflows' house rules, read line by line (no YAML dependency): a job is
// a 2-space key under `jobs:`, its body the lines indented deeper; a step is a
// `- ` at the job's step indent. actionlint checks the syntax; this checks
// what actionlint can't know Luna wants.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const dir = new URL('../../.github/workflows/', import.meta.url)
const read = (name) => readFileSync(new URL(name, dir), 'utf8')
const lines = (name) => read(name).split('\n')

// The release workflows, and pr-title.yml: least privilege and one run at a time.
const STRICT = ['release.yml', 'build-release.yml', 'pr-title.yml']
// Every workflow these slices write or pin.
const PINNED = [...STRICT, 'app.yml']
const present = (names) => names.filter((n) => existsSync(new URL(n, dir)))

/** { name: [body lines] } for every job. */
function jobs(text) {
  const all = text.split('\n')
  const start = all.findIndex((l) => l === 'jobs:')
  const out = {}
  let current = null
  for (const line of all.slice(start + 1)) {
    if (/^\S/.test(line)) break
    const key = line.match(/^ {2}([A-Za-z0-9_-]+):\s*$/)
    if (key) out[(current = key[1])] = []
    else if (current) out[current].push(line)
  }
  return out
}

/** The steps of a job body: each one's lines, from its `- ` to the next. */
function steps(body) {
  const at = body.findIndex((l) => /^ {4}steps:\s*$/.test(l))
  if (at < 0) return []
  const out = []
  for (const line of body.slice(at + 1)) {
    if (/^ {0,5}\S/.test(line)) break
    if (/^ {6}- /.test(line)) out.push([line])
    else if (out.length) out.at(-1).push(line)
  }
  return out
}

/** Every `run:` script in a file, its block included. */
function runs(text) {
  const all = text.split('\n')
  const out = []
  all.forEach((line, i) => {
    const m = line.match(/^(\s*)(?:- )?run:(.*)$/)
    if (!m) return
    const indent = m[1].length
    const block = [m[2]]
    for (const next of all.slice(i + 1)) {
      if (next.trim() && next.search(/\S/) <= indent) break
      block.push(next)
    }
    out.push(block.join('\n'))
  })
  return out
}

const stepIf = (step) => step.find((l) => /^\s+(- )?if:/.test(l)) ?? ''

test('every action is pinned by commit, its version named', () => {
  for (const name of present(PINNED)) {
    for (const line of lines(name)) {
      const m = line.match(/^\s*(?:- )?uses:\s*(\S+)(.*)$/)
      if (!m) continue
      if (m[1].startsWith('./')) continue
      assert.match(m[1], /^[\w.-]+\/[\w.-]+(\/[\w./-]+)?@[0-9a-f]{40}$/, `${name}: ${line.trim()}`)
      assert.match(m[2], /^\s+# v\d/, `${name}: ${line.trim()} names no version`)
    }
  }
})

test('least privilege and one run at a time', () => {
  const files = present(STRICT)
  for (const name of STRICT) assert.ok(files.includes(name), name)
  for (const name of files) {
    const text = read(name)
    assert.match(text, /^permissions: \{\}$/m, `${name}: top-level permissions: {}`)
    const whole = /^concurrency:$/m.test(text)
    for (const [job, body] of Object.entries(jobs(text))) {
      assert.ok(body.some((l) => /^ {4}permissions:/.test(l)), `${name}: job ${job} declares its permissions`)
      const called = body.some((l) => /^ {4}uses:/.test(l)) // a called workflow holds its own groups
      if (!whole && !called) assert.ok(body.some((l) => /^ {4}concurrency:/.test(l)), `${name}: job ${job} has a concurrency group`)
    }
  }
  for (const name of present([...PINNED])) {
    for (const script of runs(read(name))) {
      assert.doesNotMatch(script, /\$\{\{\s*secrets\./, `${name}: a secret interpolated into a script`)
      assert.doesNotMatch(script, /\$\{\{\s*(inputs\.|github\.event\.)/, `${name}: an input interpolated into a script (pass it through env)`)
    }
  }
})

// A release is cut only when the owner asks, never on a push: a beta or a
// stable, picked in the run, from main. Versions come from the tags alone.
test('release.yml cuts a beta or a stable from main, then calls the build', () => {
  const text = read('release.yml')
  assert.match(text, /^on:\n {2}workflow_dispatch:\n/m)
  const on = text.match(/^on:\n((?: .*\n|\n)*)/m)[1]
  assert.deepEqual(on.match(/^ {2}\S+:/gm), ['  workflow_dispatch:'], 'only a manual run cuts a release')
  assert.match(text, /^ {6}type:\n(?: {8}.*\n)*? {8}type: choice\n {8}options: \[beta, stable\]\n {8}default: beta$/m)
  assert.match(text, /^ {6}from:\n(?: {8}.*\n)*? {8}type: string\n {8}default: ''$/m)
  assert.match(text, /^ {6}dry_run:\n(?: {8}.*\n)*? {8}type: boolean\n {8}default: false$/m)
  const { release, build } = jobs(text)
  const r = release.join('\n')
  assert.match(r, /^ {4}if: github\.ref == 'refs\/heads\/main'$/m, 'only from main')
  assert.match(r, /runs-on: ubuntu-latest/)
  assert.match(r, /permissions:\n {6}contents: write/)
  assert.match(r, /fetch-depth: 0/)
  const cut = steps(release).find((st) => /id: cut/.test(st.join('\n'))).join('\n')
  assert.match(cut, /GH_TOKEN: \$\{\{ secrets\.GITHUB_TOKEN \}\}/)
  assert.match(cut, /TYPE: \$\{\{ inputs\.type \}\}/)
  assert.match(cut, /FROM: \$\{\{ inputs\.from \}\}/)
  assert.match(cut, /DRY_RUN: \$\{\{ inputs\.dry_run \}\}/)
  assert.match(cut, /node scripts\/release\/cut\.mjs "\$\{args\[@\]\}"/)
  for (const output of ['tag', 'version', 'prerelease']) assert.match(r, new RegExp(`${output}: \\$\\{\\{ steps\\.cut\\.outputs\\.${output} \\}\\}`))
  const b = build.join('\n')
  assert.match(b, /if: needs\.release\.outputs\.tag != ''/)
  assert.match(b, /uses: \.\/\.github\/workflows\/build-release\.yml/)
  assert.match(b, /tag: \$\{\{ needs\.release\.outputs\.tag \}\}/)
})

// No release branch: nothing pushes one or reads one, and the Release
// workflow's stable is what Promote was.
test('no workflow keeps or moves a release branch', () => {
  assert.ok(!existsSync(new URL('promote.yml', dir)), 'promote.yml is gone: Release cuts stables')
  for (const name of present(PINNED)) {
    const text = read(name)
    assert.doesNotMatch(text, /refs\/heads\/release|origin\/release|ls-remote --heads origin release/, name)
    assert.doesNotMatch(text, /semantic-release/, `${name}: cut.mjs decides versions now`)
  }
})

test('build-release.yml signs only with its secrets, and says so without them', () => {
  const text = read('build-release.yml')
  assert.match(text, /^ {2}workflow_call:$/m)
  assert.match(text, /^ {2}workflow_dispatch:$/m)
  const { package: pkg, notice } = jobs(text)
  const p = pkg.join('\n')
  assert.match(p, /runs-on: xcode-27/)
  assert.match(p, /timeout-minutes: 60/)
  assert.match(p, /permissions:\n {6}contents: write/)
  assert.match(p, /concurrency:\n {6}group: luna-feed\n {6}cancel-in-progress: false/)
  for (const flag of ['HAS_SIGNING', 'HAS_FEED']) assert.match(p, new RegExp(`^ {6}${flag}: \\$\\{\\{ `, 'm'), `${flag} in the job env`)

  const all = steps(pkg)
  for (const step of all) {
    const body = step.join('\n')
    if (/release\.sh|security import|notarytool|security create-keychain|base64 --decode/m.test(body) && !/always\(\)/.test(stepIf(step)))
      assert.match(stepIf(step), /env\.HAS_SIGNING == 'true'/, `this step needs the signing secrets:\n${body}`)
    if (/publish-feed\.mjs/.test(body)) assert.match(stepIf(step), /env\.HAS_SIGNING == 'true' && env\.HAS_FEED == 'true'/)
  }
  const unsigned = all.find((s) => /signing secrets are not set/.test(s.join('\n')))
  assert.ok(unsigned, 'a summary when the signing secrets are absent')
  assert.match(stepIf(unsigned), /env\.HAS_SIGNING != 'true'/)
  assert.ok(all.some((s) => /Feed not updated/.test(s.join('\n')) && /env\.HAS_FEED != 'true'/.test(stepIf(s))), 'a summary when the feed secrets are absent')
  const cleanup = all.at(-1)
  assert.match(stepIf(cleanup), /always\(\)/)
  assert.match(cleanup.join('\n'), /security delete-keychain/)
  assert.match(cleanup.join('\n'), /AuthKey\.p8/)
  assert.match(p, /gh release upload "\$TAG" [^\n]*--clobber/)
  assert.match(p, /retention-days: 7/)

  const n = notice.join('\n')
  // A cancelled build leaves a tag with no assets: said as loudly as a failure (self-review N1).
  assert.match(n, /^ {4}if: failure\(\) \|\| cancelled\(\)$/m)
  assert.match(n, /permissions:\n {6}issues: write/)
  assert.match(n, /Release pipeline failed/)
})

// sign_update is the only thing that needs Sparkle's private key. Anywhere
// else it leaks: xcodebuild's script phases print their environment, and the
// escaping they log defeats GitHub's masking (security-review S1).
test('the Sparkle key reaches only the step that signs the zip', () => {
  for (const name of present(PINNED)) {
    const keyed = lines(name).filter((l) => /^\s*SPARKLE_ED_PRIVATE_KEY:/.test(l))
    if (name !== 'build-release.yml') { assert.equal(keyed.length, 0, `${name} hands out SPARKLE_ED_PRIVATE_KEY`); continue }
    const signing = steps(jobs(read(name)).package).filter((s) => s.some((l) => /^\s*SPARKLE_ED_PRIVATE_KEY:/.test(l)))
    assert.equal(keyed.length, 1, 'one SPARKLE_ED_PRIVATE_KEY in build-release.yml, in one step\'s env')
    assert.equal(signing.length, 1)
    const body = signing[0].join('\n')
    assert.match(body, /name: Sign the zip for Sparkle/)
    assert.match(body, /release\.sh "\$VERSION" --sparkle-sign-only --out "\$RUNNER_TEMP\/out"/)
    assert.doesNotMatch(body, /xcodebuild|xcodegen|--build-number/, 'the signing step builds nothing')
  }
  const build = steps(jobs(read('build-release.yml')).package).find((s) => /release\.sh "\$VERSION" --build-number/.test(s.join('\n')))
  assert.ok(build, 'the build step')
  assert.doesNotMatch(build.join('\n'), /SPARKLE/)
})

// The keychain holds the Developer ID key, unlocked, open to any process (-A),
// and the notary key sits in RUNNER_TEMP: both go before any npm package runs
// (security-review S2). The always() cleanup stays, for a run that failed.
test('the signing keys are gone before any Node step', () => {
  const all = steps(jobs(read('build-release.yml')).package)
  const at = (re) => all.findIndex((s) => re.test(s.join('\n')))
  const build = at(/release\.sh "\$VERSION" --build-number/)
  const drop = at(/name: Drop the signing keys/)
  assert.ok(build >= 0 && drop === build + 1, 'the keys are dropped right after the build')
  const body = all[drop].join('\n')
  assert.match(stepIf(all[drop]), /env\.HAS_SIGNING == 'true'/)
  assert.match(body, /security delete-keychain "\$KEYCHAIN_PATH"/)
  assert.match(body, /rm -f "\$RUNNER_TEMP\/AuthKey\.p8"/)
  const node = all.map((s, i) => [s.join('\n'), i])
    .filter(([b]) => /pnpm\/action-setup|actions\/setup-node|\bpnpm |\bnode |\bnpx /.test(b)).map(([, i]) => i)
  assert.ok(node.length >= 3, 'the feed\'s Node steps')
  for (const i of node) assert.ok(i > drop, `a Node step before the keys are dropped:\n${all[i].join('\n')}`)
  assert.match(stepIf(all.at(-1)), /always\(\)/, 'the always() cleanup stays, last')
})

// dmgbuild lays out the DMG inside the build step, so what runs is pinned to
// the byte: wheels only (no setup.py runs), every file's hash in
// apple/dmg/requirements.txt. It is installed before any key is on the
// runner, by a step that holds no secret, into the venv release.sh looks in.
test('dmgbuild is installed pinned by hash, before any key, with no secret', () => {
  const all = steps(jobs(read('build-release.yml')).package)
  const at = (re) => all.findIndex((s) => re.test(s.join('\n')))
  const install = at(/name: Install dmgbuild/), keychain = at(/name: Temporary keychain/), which = at(/name: Which version/)
  assert.ok(install >= 0, 'an Install dmgbuild step')
  assert.ok(which < install && install < keychain, 'after Which version, before the keychain')
  const body = all[install].join('\n')
  assert.match(stepIf(all[install]), /env\.HAS_SIGNING == 'true'/)
  assert.doesNotMatch(body, /secrets\.|^\s+env:/m, 'no env, no secret')
  assert.match(body, /python3 -m venv apple\/\.build\/dmgbuild/)
  assert.match(body, /apple\/\.build\/dmgbuild\/bin\/pip install --require-hashes --only-binary :all: --no-deps -r apple\/dmg\/requirements\.txt/)
  const reqs = readFileSync(new URL('../../apple/dmg/requirements.txt', import.meta.url), 'utf8')
  for (const pkg of ['dmgbuild', 'ds_store', 'mac_alias'])
    assert.match(reqs, new RegExp(`^${pkg}==\\d+\\.\\d+\\.\\d+ \\\\\\n\\s+--hash=sha256:[0-9a-f]{64}`, 'm'), `${pkg} pinned by version and hash`)
})

// Signing and feed secrets live in the `release` Environment, whose rules let
// only main and v* tags deploy (docs/notch/RELEASING.md): every job that
// reads one names it (security-review S3).
test('every job that reads a release secret runs in the release Environment', () => {
  let seen = 0
  for (const name of present(PINNED)) {
    for (const [job, body] of Object.entries(jobs(read(name)))) {
      const text = body.join('\n')
      if (/^ {4}uses:/m.test(text)) continue // a called workflow: its own jobs name it
      const secrets = [...text.matchAll(/secrets\.([A-Z_]+)/g)].map((m) => m[1]).filter((s) => s !== 'GITHUB_TOKEN')
      if (!secrets.length) continue
      seen++
      assert.ok(body.includes('    environment: release'), `${name}: job ${job} reads ${secrets[0]} outside the release Environment`)
    }
  }
  assert.ok(seen >= 1, 'build-release.yml\'s package job, at least')
})

/** A step's `run: |` block, dedented: the script GitHub runs. */
function script(step) {
  const at = step.findIndex((l) => /^\s+run: \|\s*$/.test(l))
  assert.ok(at >= 0, 'a run: | block')
  const body = step.slice(at + 1)
  const indent = Math.min(...body.filter((l) => l.trim()).map((l) => l.search(/\S/)))
  return body.map((l) => l.slice(indent)).join('\n')
}

// A manual run names any tag: only one Release made, on main, is built (a
// stable sits on a beta's commit or main's). The check is the workflow's own
// script, run here on a repository; it can't come from the tag's checkout,
// which the tag's author controls.
test('Which version builds only a tag on origin/main', () => {
  const all = steps(jobs(read('build-release.yml')).package)
  const at = (re) => all.findIndex((s) => re.test(s.join('\n')))
  const checkout = at(/uses: actions\/checkout@/), which = at(/name: Which version/), keychain = at(/name: Temporary keychain/)
  assert.ok(checkout >= 0 && checkout < which && which < keychain, 'checkout, then Which version, then any secret')
  assert.match(all[checkout].join('\n'), /ref: refs\/tags\/\$\{\{ inputs\.tag \}\}/, 'only a tag is checked out')
  assert.match(all[checkout].join('\n'), /fetch-depth: 0/, 'the whole history, for the ancestry')

  const dir = mkdtempSync(join(tmpdir(), 'which-version-'))
  const env = { PATH: process.env.PATH, HOME: dir, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1',
    GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t' }
  const git = (...args) => {
    const r = spawnSync('git', args, { cwd: dir, encoding: 'utf8', env })
    assert.equal(r.status, 0, r.stderr)
    return r.stdout.trim()
  }
  const commit = (m) => { git('commit', '-q', '--allow-empty', '-m', m); return git('rev-parse', 'HEAD') }
  git('init', '-q', '-b', 'main')
  const seed = commit('seed'), beta = commit('feat: a'), head = commit('fix: b')
  git('update-ref', 'refs/remotes/origin/main', head)
  git('checkout', '-q', '-b', 'side', seed)
  const side = commit('feat: someone else\'s')
  git('tag', '-a', 'v0.2.0-beta.1', beta, '-m', 'beta')
  git('tag', 'v0.2.0', beta) // a stable on its beta's commit
  git('tag', 'v0.2.1', head) // a stable from main
  git('tag', 'v0.1.1', seed)
  git('tag', 'v0.3.0-beta.1', side)
  git('tag', 'v0.3.0', side)
  git('checkout', '-q', '--detach', beta)

  const file = join(dir, 'which.sh')
  writeFileSync(file, script(all[which]))
  const run = (tag) => {
    const out = join(dir, `env-${Math.random()}`)
    writeFileSync(out, '')
    const r = spawnSync('bash', ['--noprofile', '--norc', '-eo', 'pipefail', file], { cwd: dir, encoding: 'utf8', env: { ...env, TAG: tag, GITHUB_ENV: out } })
    return { ...r, env: readFileSync(out, 'utf8') }
  }
  for (const [tag, version] of [['v0.2.0-beta.1', '0.2.0-beta.1'], ['v0.2.0', '0.2.0'], ['v0.2.1', '0.2.1'], ['v0.1.1', '0.1.1']]) {
    const r = run(tag)
    assert.equal(r.status, 0, `${tag}: ${r.stdout}${r.stderr}`)
    assert.equal(r.env, `VERSION=${version}\n`, tag)
  }
  for (const [tag, why] of [
    ['v0.3.0-beta.1', /not on origin\/main/],
    ['v0.3.0', /not on origin\/main/],
    ['v9.9.9', /no tag v9\.9\.9/],
    ['main', /not a release tag/],
    ['v0.2.0-rc.1', /not a release tag/],
  ]) {
    const r = run(tag)
    assert.notEqual(r.status, 0, tag)
    assert.match(r.stdout, why, tag)
    assert.equal(r.env, '', `${tag}: no VERSION`)
  }
})

// The release group is one version decision at a time: the short job that
// cuts a tag holds it, and nothing else. Held for a whole Mac build, a
// pending run would be cancelled by the next one to queue (self-review Y1).
// The builds queue on luna-feed instead.
test('the release group holds only the job that cuts a version', () => {
  const text = read('release.yml')
  assert.doesNotMatch(text, /^concurrency:/m, 'release.yml: no workflow-wide group')
  const all = jobs(text)
  assert.match(all.release.join('\n'), /^ {4}concurrency:\n {6}group: release\n {6}cancel-in-progress: false$/m, 'release holds release')
  assert.ok(!all.build.some((l) => /concurrency:|group: release/.test(l)), 'the build holds no release group')
  assert.match(all.build.join('\n'), /uses: \.\/\.github\/workflows\/build-release\.yml/)
  assert.match(jobs(read('build-release.yml')).package.join('\n'), /concurrency:\n {6}group: luna-feed\n/)
  for (const name of present(PINNED)) {
    const groups = read(name).split('\n').filter((l) => /^\s*group: release\s*(#.*)?$/.test(l))
    assert.equal(groups.length, name === 'release.yml' ? 1 : 0, name)
  }
})

test('app.yml: no tag builds, and the release tools are tested', () => {
  const text = read('app.yml')
  assert.doesNotMatch(text, /tags:/)
  const tools = jobs(text)['release-tools'].join('\n')
  assert.match(tools, /runs-on: ubuntu-latest/)
  assert.match(tools, /contents: read/)
  assert.match(tools, /pnpm install --frozen-lockfile/)
  assert.match(tools, /pnpm test:release/)
})

test('the scanner reads jobs and steps', () => {
  const sample = 'on: push\njobs:\n  a:\n    permissions: {}\n    steps:\n      - run: x\n      - if: y\n        run: |\n          z\n  b:\n    uses: ./w.yml\n'
  const j = jobs(sample)
  assert.deepEqual(Object.keys(j), ['a', 'b'])
  assert.equal(steps(j.a).length, 2)
  assert.equal(stepIf(steps(j.a)[1]).trim(), '- if: y')
})
