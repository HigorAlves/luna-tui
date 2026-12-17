// scripts/notch/release.sh, through its --plan path: the steps it would take,
// in order, for CI (API key) and for the Mac (keychain profile), signed and
// unsigned, and its refusals. --plan runs no tool except `security
// find-identity`, which RELEASE_IDENTITY skips, so this runs on any OS. The
// two checks a real run makes on what it built are its functions, sourced.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const script = new URL('../../scripts/notch/release.sh', import.meta.url).pathname
const identity = 'Developer ID Application: Higor Alves (7XT3263AUJ)'
const ci = { NOTARY_KEY_PATH: '/tmp/key.p8', NOTARY_KEY_ID: 'ABC123', NOTARY_ISSUER: 'issuer-uuid' }
const run = (args, env = {}) =>
  spawnSync('bash', [script, ...args], { encoding: 'utf8', env: { PATH: process.env.PATH, RELEASE_IDENTITY: identity, ...env } })
const plan = (args, env) => {
  const r = run(['--plan', ...args], env)
  assert.equal(r.status, 0, r.stderr)
  return r.stdout.trim().split('\n')
}
// The functions a real run calls on what it built, sourced without running.
const source = (body) =>
  spawnSync('bash', ['-c', `source "${script}"; ${body}`], { encoding: 'utf8', env: { PATH: process.env.PATH } })
const macOnly = { skip: process.platform !== 'darwin' && 'needs plutil' }

test('the Mac with the key in its env: archive, export, notarize and staple both, then sign for Sparkle', () => {
  assert.deepEqual(plan(['0.2.0-beta.1', '--build-number', '65'], { ...ci, SPARKLE_ED_PRIVATE_KEY: 'secret' }), [
    'xcodegen',
    'archive MARKETING_VERSION=0.2.0-beta.1 CURRENT_PROJECT_VERSION=65',
    'export developer-id',
    'verify codesign',
    'notarize app --key --key-id --issuer',
    'staple app',
    'spctl app',
    'zip Luna-0.2.0-beta.1.zip',
    'volume icon',
    'dmgbuild Luna-0.2.0-beta.1.dmg',
    'sign dmg',
    'notarize dmg --key --key-id --issuer',
    'staple dmg',
    'spctl dmg',
    'sparkle-sign',
    'release.env',
  ])
})

// CI builds without the Sparkle key in its env (xcodebuild's script phases
// would log it), then signs in a step of its own: --sparkle-sign-only.
test('CI signs for Sparkle in its own step, which builds nothing', () => {
  const build = plan(['0.2.0-beta.1', '--build-number', '65'], ci)
  assert.ok(!build.includes('sparkle-sign'), build.join('\n'))
  assert.equal(build.at(-1), 'release.env')
  assert.deepEqual(plan(['0.2.0-beta.1', '--sparkle-sign-only', '--out', '/tmp/out'], { SPARKLE_ED_PRIVATE_KEY: 'secret' }), [
    'sparkle-sign',
    'release.env signature',
  ])
  assert.deepEqual(plan(['0.2.0-beta.1', '--sparkle-sign-only', '--out', '/tmp/out', '--sparkle-keychain']), ['sparkle-sign', 'release.env signature'])
  for (const [args, env, why] of [
    [['0.2.0-beta.1', '--sparkle-sign-only', '--out', '/tmp/out'], {}, /no Sparkle key/],
    [['0.2.0-beta.1', '--sparkle-sign-only'], { SPARKLE_ED_PRIVATE_KEY: 'secret' }, /--out/],
    [['0.2.0-beta.1', '--sparkle-sign-only', '--out', '/tmp/out', '--dry-run'], { SPARKLE_ED_PRIVATE_KEY: 'secret' }, /--dry-run/],
  ]) {
    const r = run(['--plan', ...args], env)
    assert.notEqual(r.status, 0, args.join(' '))
    assert.match(r.stderr, why, args.join(' '))
  }
})

// What the signing step adds: the signature and the length, in place of any
// already there, the rest of release.env as the build wrote it.
test('the signature step rewrites only its two lines of release.env', macOnly, () => {
  const dir = mkdtempSync(join(tmpdir(), 'luna-sign-'))
  writeFileSync(join(dir, 'release.env'), 'VERSION=0.2.0-beta.1\nBUILD=65\nED_SIGNATURE=old\nLENGTH=1\nDMG_LENGTH=9\n')
  const r = source(`out="${dir}"; ed_signature=c2ln; ed_length=42; write_signature`)
  assert.equal(r.status, 0, r.stderr)
  assert.equal(readFileSync(join(dir, 'release.env'), 'utf8'), 'VERSION=0.2.0-beta.1\nBUILD=65\nDMG_LENGTH=9\nED_SIGNATURE=c2ln\nLENGTH=42\n')
})

test('the Mac: the keychain profile, and no Sparkle signature without the key', () => {
  const steps = plan(['0.2.0', '--build-number', '65'])
  assert.ok(steps.includes('notarize app --keychain-profile luna-notary'), steps.join('\n'))
  assert.ok(!steps.includes('sparkle-sign'))
  assert.equal(steps.at(-1), 'release.env')
  assert.ok(plan(['0.2.0', '--build-number', '65'], { NOTARY_PROFILE: 'other' }).includes('notarize app --keychain-profile other'))
  assert.ok(plan(['0.2.0', '--build-number', '65', '--sparkle-keychain']).includes('sparkle-sign'))
})

test('an Individual API key has no issuer', () => {
  const steps = plan(['0.2.0', '--build-number', '65'], { ...ci, NOTARY_ISSUER: '' })
  assert.ok(steps.includes('notarize app --key --key-id'), steps.join('\n'))
})

test('a dry run notarizes, staples, checks and signs nothing', () => {
  const steps = plan(['0.2.0-beta.1', '--build-number', '65', '--dry-run'], { ...ci, SPARKLE_ED_PRIVATE_KEY: 'secret' })
  assert.deepEqual(steps, [
    'xcodegen',
    'archive MARKETING_VERSION=0.2.0-beta.1 CURRENT_PROJECT_VERSION=65',
    'export developer-id',
    'verify codesign',
    'zip Luna-0.2.0-beta.1.zip',
    'volume icon',
    'dmgbuild Luna-0.2.0-beta.1.dmg',
    'sign dmg',
    'release.env',
  ])
})

test('a dry run with no Developer ID builds unsigned', () => {
  assert.deepEqual(plan(['0.1.1', '--build-number', '65', '--dry-run'], { RELEASE_IDENTITY: '' }), [
    'xcodegen',
    'archive MARKETING_VERSION=0.1.1 CURRENT_PROJECT_VERSION=65 unsigned',
    'copy app',
    'zip Luna-0.1.1.zip',
    'volume icon',
    'dmgbuild Luna-0.1.1.dmg',
    'release.env',
  ])
  const r = run(['--plan', '0.1.1', '--build-number', '65'], { RELEASE_IDENTITY: '' })
  assert.equal(r.status, 1)
  assert.match(r.stderr, /Developer ID/)
})

// dmgbuild lays the DMG out (apple/dmg/dmg-settings.py). A build without it
// says so before it archives anything; --plan runs nothing, so needs nothing.
test('without dmgbuild a build stops at once and says how to install it; --plan needs none', () => {
  const missing = { DMGBUILD: '/nonexistent/dmgbuild' }
  const r = run(['0.2.0-beta.1', '--build-number', '65', '--dry-run'], missing)
  assert.equal(r.status, 1)
  assert.match(r.stderr, /dmgbuild/)
  assert.match(r.stderr, /apple\/dmg\/requirements\.txt/)
  assert.doesNotMatch(r.stdout, /xcodegen|archive/, 'nothing built')
  assert.ok(plan(['0.2.0-beta.1', '--build-number', '65', '--dry-run'], missing).includes('dmgbuild Luna-0.2.0-beta.1.dmg'))
})

// The volume icon is the bundle's Eclipse, made into .icns at build time from
// AppIcon.appiconset: every size iconutil takes, the 1024 among them.
test('the volume icon is AppIcon.appiconset, every size, as one .icns', macOnly, () => {
  const out = mkdtempSync(join(tmpdir(), 'luna-volicon-'))
  const root = new URL('../../apple', import.meta.url).pathname
  const r = source(`root="${root}"; out="${out}"; volume_icon`)
  assert.equal(r.status, 0, r.stderr)
  const icns = readFileSync(join(out, 'VolumeIcon.icns'))
  assert.equal(icns.subarray(0, 4).toString('latin1'), 'icns')
  // ic04…ic10: 16, 32, 64 (16@2x), 128, 256, 512, 1024 (512@2x), and the @2x of 32, 128, 256.
  for (const type of ['ic04', 'ic05', 'ic07', 'ic08', 'ic09', 'ic10', 'ic11', 'ic12', 'ic13', 'ic14'])
    assert.ok(icns.includes(Buffer.from(type, 'latin1')), `${type} in the .icns`)
})

test('versions: x.y.z or x.y.z-beta.n, nothing else', () => {
  for (const v of ['0.2.0', '0.2.0-beta.12', '1.0.0-beta.1']) assert.equal(run(['--plan', v, '--build-number', '1']).status, 0, v)
  for (const args of [['1.2'], ['v0.2.0'], ['0.2.0-rc.1'], [], ['0.2.0', '--publish']]) {
    const r = run(['--plan', ...args])
    assert.equal(r.status, 2, args.join(' '))
    assert.match(r.stderr, /usage: scripts\/notch\/release\.sh <version>/)
  }
})


test('the exported app must carry the real Sparkle public key', macOnly, () => {
  const dir = mkdtempSync(join(tmpdir(), 'luna-release-'))
  const app = (name, key) => {
    const contents = join(dir, name, 'Contents')
    mkdirSync(contents, { recursive: true })
    const set = key === undefined ? '' : `-insert SUPublicEDKey -string '${key}'`
    spawnSync('bash', ['-c', `plutil -create xml1 "${contents}/Info.plist" && ${set ? `plutil ${set} "${contents}/Info.plist"` : 'true'}`])
    return join(dir, name)
  }
  assert.equal(source(`check_public_key "${app('Good.app', 'pZ0mC2v3Yxk1w==')}"`).status, 0)
  for (const bad of [app('None.app'), app('Placeholder.app', 'SET-BEFORE-FIRST-RELEASE')]) {
    const r = source(`check_public_key "${bad}"`)
    assert.equal(r.status, 1, bad)
    assert.match(r.stderr, /the Sparkle public key is not set/)
  }
})

test('a notarization is trusted only when its status says Accepted', macOnly, () => {
  assert.equal(source(`check_notary '{"id":"abc-1","status":"Accepted","message":"ok"}'`).status, 0)
  const r = source(`check_notary '{"id":"abc-2","status":"Invalid","message":"no"}'`)
  assert.equal(r.status, 1)
  assert.match(r.stderr, /notarytool log abc-2/)
  assert.equal(source(`check_notary 'not json'`).status, 1)
})
