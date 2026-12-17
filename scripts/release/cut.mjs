// The one place a version is decided, from tags alone (no release branch):
//
//   node scripts/release/cut.mjs beta [--dry-run]
//   node scripts/release/cut.mjs stable [--from <beta tag> | --from main] [--dry-run]
//
// beta    the next beta from main's HEAD, by semantic-release's rule for a
//         pre-release branch (nextBeta), or none when no commit since the last
//         release has a releasing type.
// stable  a beta made stable on its own commit, vX.Y.Z (the latest beta, or
//         --from's), or main's HEAD itself with --from main, its version from
//         the commits since the last stable.
//
// Commits are read and the notes written by the same semantic-release plugins
// and settings as before (release.config.mjs), so the notes keep the shape
// notes.mjs parses. Then `gh release create` makes the tag and the GitHub
// release (a pre-release for a beta), and version, tag and prerelease go to
// $GITHUB_OUTPUT for the build. --dry-run says what would happen (the version
// as `luna-next-version=`, which dry-run.sh reads, and the notes) and writes
// nothing anywhere. A refusal is a ::error:: and exit 1, before anything is made.
import { appendFileSync, mkdtempSync, writeFileSync } from 'node:fs'
import { execFileSync, spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { analyzeCommits } from '@semantic-release/commit-analyzer'
import { generateNotes } from '@semantic-release/release-notes-generator'
import config from '../../release.config.mjs'

const TAG = /^v(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?$/

/** `{ version, base, beta, tag }` for a release tag, else null. */
export function parse(tag) {
  const m = String(tag ?? '').match(TAG)
  if (!m) return null
  const base = `${m[1]}.${m[2]}.${m[3]}`
  const beta = m[4] === undefined ? null : Number(m[4])
  return { version: beta === null ? base : `${base}-beta.${beta}`, base, beta, tag }
}

const parts = (v) => v.base.split('.').map(Number)

/** Semver's order: by X.Y.Z, then a beta before its stable, then by N. */
export function compare(a, b) {
  const [x, y] = [parts(a), parts(b)]
  for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] - y[i]
  if (a.beta === b.beta) return 0
  if (a.beta === null) return 1
  if (b.beta === null) return -1
  return a.beta - b.beta
}

/** X.Y.Z bumped by `type`: patch, minor or major. */
export function inc(version, type) {
  const [x, y, z] = version.split('.').map(Number)
  if (type === 'major') return `${x + 1}.0.0`
  if (type === 'minor') return `${x}.${y + 1}.0`
  return `${x}.${y}.${z + 1}`
}

/** The highest of parsed tags, or null. */
export function latest(parsed) {
  return parsed.reduce((best, t) => (!best || compare(t, best) > 0 ? t : best), null)
}

/**
 * The next beta, as semantic-release cut it on main: after a beta, its next
 * number, unless the last stable bumped by the commits since the last release
 * is higher (it then starts at beta.1); after a stable, that stable bumped.
 * null when no commit releases, or before the seed tag.
 */
export function nextBeta({ tags, bump }) {
  const all = tags.map(parse).filter(Boolean)
  if (!all.length || !bump) return null
  const last = latest(all)
  if (last.beta === null) return `${inc(last.version, bump)}-beta.1`
  const next = parse(`v${last.base}-beta.${last.beta + 1}`)
  const stable = latest(all.filter((t) => t.beta === null))
  const fresh = stable && parse(`v${inc(stable.version, bump)}-beta.1`)
  return (fresh && compare(fresh, next) > 0 ? fresh : next).version
}

/**
 * A stable: `{ version, tag, sha, from }`, else `{ reason }`.
 * from: '' (the latest beta), a beta tag, or 'main' (`head`, its version the
 * last stable bumped by `sinceStable`). shas: a beta tag's commit; onMain(tag).
 */
export function planStable({ tags, shas, onMain, head, from, sinceStable }) {
  const all = tags.map(parse).filter(Boolean)
  if (!all.length) return { reason: 'no release tag yet: create the v0.1.1 seed tag first (docs/notch/RELEASING.md)' }
  const stable = latest(all.filter((t) => t.beta === null))
  const taken = (tag) => all.some((t) => t.tag === tag)

  if (from === 'main') {
    if (!stable) return { reason: 'no stable tag yet to count from' }
    if (!sinceStable) return { reason: `nothing to release since ${stable.tag}: no commit since has a releasing type` }
    const version = inc(stable.version, sinceStable), tag = `v${version}`
    if (taken(tag)) return { reason: `${tag} already exists` }
    return { version, tag, sha: head, from: 'main' }
  }

  let beta
  if (!from) {
    beta = latest(all.filter((t) => t.beta !== null))
    if (!beta) return { reason: `no beta since ${stable?.tag ?? 'the seed'} to make stable` }
  } else {
    beta = parse(from)
    if (!beta || beta.beta === null) return { reason: `${from} is not a beta tag (v0.2.0-beta.3) or main` }
    if (!taken(from)) return { reason: `there is no tag ${from}` }
  }
  if (!onMain(beta.tag)) return { reason: `${beta.tag} is not on main` }
  const tag = `v${beta.base}`
  if (taken(tag)) return { reason: `${tag} already exists` }
  if (stable && compare(parse(tag), stable) < 0) return { reason: `${tag} is older than ${stable.tag}` }
  return { version: beta.base, tag, sha: shas[beta.tag], from: beta.tag }
}

/** The lines the build job reads from $GITHUB_OUTPUT. */
export function outputs(version, tag) {
  return [`version=${version}`, `tag=${tag}`, `prerelease=${version.includes('-')}`]
}

// ---------------------------------------------------------------------------

const git = (...args) => execFileSync('git', args, { encoding: 'utf8', maxBuffer: 64 << 20 }).trim()
const isAncestor = (a, b) => spawnSync('git', ['merge-base', '--is-ancestor', a, b]).status === 0
const plugin = (name) => config.plugins.find((p) => [p].flat()[0] === name)[1]
const logger = { log() {}, warn() {}, error: console.error, success() {} }

// The repository also holds the machine, the factory and their tools: only a
// commit that changes one of these paths counts toward the app's release.
export const APP_PATHS = ['apple/', 'scripts/notch/', 'tools/plugins/luna/', 'tools/plugins/luna-codex/', 'docs/notch/']

/** The app's commits in `range` (`a..b`, or all up to b), as the plugins read them. */
function commits(range) {
  const out = git('log', '--format=%H%x1f%cI%x1f%B%x1e', range, '--', ...APP_PATHS)
  return out.split('\x1e').map((r) => r.trim()).filter(Boolean).map((r) => {
    const [hash, committerDate, message] = r.split('\x1f')
    return { hash, committerDate, message: message.trim() }
  })
}

function context(list, lastRelease, nextRelease) {
  return {
    commits: list, logger, cwd: process.cwd(), env: process.env,
    options: { repositoryUrl: git('remote', 'get-url', 'origin') },
    lastRelease, nextRelease,
  }
}

const bumpOf = (list) => (list.length ? analyzeCommits(plugin('@semantic-release/commit-analyzer'), context(list, {}, {})) : null)
const range = (from, to) => (from ? `${from.tag}..${to}` : to)

function say(line) {
  console.log(line)
  if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, line + '\n')
}

function refuse(reason) {
  console.log(`::error::No release: ${reason}`)
  console.error(`cut: ${reason}`)
  return 1
}

const usage = 'usage: cut.mjs beta [--dry-run] | cut.mjs stable [--from <beta tag>|main] [--dry-run]'

async function main(args) {
  const [type, ...rest] = args
  let from = '', dryRun = false
  for (let i = 0; i < rest.length; i++) {
    if (rest[i] === '--dry-run') dryRun = true
    else if (rest[i] === '--from' && i + 1 < rest.length) from = rest[++i]
    else { console.error(usage); return 2 }
  }
  if (type !== 'beta' && type !== 'stable') { console.error(usage); return 2 }
  if (type === 'beta' && from) return refuse('--from is for a stable')
  // A malformed --from is refused before git is asked anything about it.
  if (from && from !== 'main' && !parse(from)) return refuse(`${from} is not a beta tag (v0.2.0-beta.3) or main`)

  const head = git('rev-parse', 'HEAD')
  const tags = git('tag', '-l', 'v*').split('\n').filter((t) => parse(t))
  if (!tags.length) {
    say('### No release yet')
    say('Before the first release: create the `v0.1.1` seed tag (docs/notch/RELEASING.md).')
    return 0
  }
  const lastStable = (list) => latest(list.map(parse).filter((t) => t.beta === null))

  let plan, lastRelease
  if (type === 'beta') {
    const onBranch = git('tag', '--merged', head, '-l', 'v*').split('\n').filter((t) => parse(t))
    const last = latest(onBranch.map(parse))
    const version = nextBeta({ tags: onBranch, bump: last && (await bumpOf(commits(range(last, head)))) })
    if (!version) { say(`No release due on main: no commit since ${last?.tag ?? 'the seed'} has a releasing type.`); return 0 }
    plan = { version, tag: `v${version}`, sha: head, from: 'main' }
    lastRelease = last
  } else {
    const stable = lastStable(tags)
    const shas = Object.fromEntries(tags.filter((t) => parse(t).beta !== null).map((t) => [t, git('rev-list', '-n1', t)]))
    const sinceStable = from === 'main' ? await bumpOf(commits(range(stable, head))) : null
    plan = planStable({ tags, shas, onMain: (t) => isAncestor(shas[t], 'origin/main'), head, from, sinceStable })
    if (!plan.version) return refuse(plan.reason)
    lastRelease = stable
  }

  const list = commits(range(lastRelease, plan.sha))
  const notes = await generateNotes(plugin('@semantic-release/release-notes-generator'), context(list,
    lastRelease ? { gitTag: lastRelease.tag, version: lastRelease.version } : {},
    { gitTag: plan.tag, version: plan.version }))
  const beta = plan.version.includes('-')

  console.log(`luna-next-version=${plan.version}`)
  say(`### ${beta ? 'Beta' : 'Stable'} ${plan.tag}${dryRun ? ' (dry run: nothing made)' : ''}`)
  say(`${plan.from} → ${plan.tag} at ${plan.sha}`)
  console.log(notes)
  if (dryRun) return 0

  const file = join(mkdtempSync(join(tmpdir(), 'luna-notes-')), 'notes.md')
  writeFileSync(file, notes)
  execFileSync('gh', ['release', 'create', plan.tag, '--target', plan.sha, '--title', `Luna ${plan.version}`,
    '--notes-file', file, beta ? '--prerelease' : '--latest'], { stdio: 'inherit' })
  const lines = outputs(plan.version, plan.tag)
  if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, lines.join('\n') + '\n')
  else console.log(lines.join('\n'))
  return 0
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).then((code) => { process.exitCode = code }, (e) => { console.error(e); process.exitCode = 1 })
}
