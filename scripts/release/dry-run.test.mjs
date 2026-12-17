// dry-run.sh: the release built on the Mac, unpublished, at the version
// cut.mjs would cut (or one given), and its cheap --plan look.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const dryRun = (args, env = {}) =>
  spawnSync('bash', ['scripts/release/dry-run.sh', ...args], { env: { ...process.env, RELEASE_IDENTITY: '', ...env }, encoding: 'utf8' })

test('dry-run.sh --build-only skips cut.mjs', () => {
  const r = dryRun(['--', '--build-only', '0.2.0-beta.1', '--plan'], { CUT: 'false' })
  assert.equal(r.status, 0, r.stderr)
  const steps = r.stdout.trim().split('\n')
  assert.ok(steps.some((s) => /^archive MARKETING_VERSION=0\.2\.0-beta\.1 CURRENT_PROJECT_VERSION=\d+ unsigned$/.test(s)), r.stdout)
  assert.ok(!steps.some((s) => /^(notarize|staple|spctl|sparkle-sign)/.test(s)), r.stdout)
  assert.equal(dryRun(['--bogus']).status, 2)
  assert.equal(dryRun(['--build-only']).status, 2)
})

const stubs = () => {
  const dir = mkdtempSync(join(tmpdir(), 'cut-'))
  const fake = (name, body) => {
    const path = join(dir, name)
    writeFileSync(path, `#!/usr/bin/env bash\n${body}\n`)
    chmodSync(path, 0o755)
    return path
  }
  return { dir, fake }
}

// --plan alone is the cheap look at release.sh's steps: it asks nothing of cut.mjs.
test('dry-run.sh --plan alone skips cut.mjs', () => {
  const { dir, fake } = stubs()
  const asked = join(dir, 'asked')
  const r = dryRun(['--', '--plan'], { CUT: fake('cut', `touch "${asked}"; exit 1`) })
  assert.equal(r.status, 0, r.stderr)
  assert.ok(!existsSync(asked), 'cut.mjs was not run')
  assert.match(r.stdout, /^archive MARKETING_VERSION=0\.0\.0-beta\.1 CURRENT_PROJECT_VERSION=\d+ unsigned$/m)
  assert.match(r.stderr, /cut\.mjs not asked.*stand-in version 0\.0\.0-beta\.1.*--build-only/)
})

test('dry-run.sh builds the beta cut.mjs would cut, or says none is due', () => {
  const { dir, fake } = stubs()
  const env = { RELEASE_SH: fake('release', `echo "release.sh $*" > "${join(dir, 'built')}"`) }
  const built = () => (existsSync(join(dir, 'built')) ? readFileSync(join(dir, 'built'), 'utf8').trim() : null)
  const due = dryRun([], { ...env, CUT: fake('due', '[ "$*" = "beta --dry-run" ] || exit 9; echo "luna-next-version=0.2.0-beta.1"') })
  assert.equal(due.status, 0, due.stderr)
  assert.equal(built(), 'release.sh 0.2.0-beta.1 --dry-run')
  rmSync(join(dir, 'built'))
  const none = dryRun([], { ...env, CUT: fake('none', 'echo "No release due on main: no commit since v0.2.0-beta.1 has a releasing type."') })
  assert.equal(none.status, 0, none.stderr)
  assert.match(none.stdout, /No release due on \S+/)
  assert.equal(built(), null)
  const failed = dryRun([], { ...env, CUT: fake('fail', 'echo boom >&2; exit 3') })
  assert.notEqual(failed.status, 0)
  assert.equal(built(), null)
})
