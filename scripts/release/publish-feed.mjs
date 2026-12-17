// The feed's one I/O module: puts a release's signed zip and its DMG on Vercel
// Blob, then upserts appcast.xml, releases.json and latest.json beside them
// (docs/notch/RELEASING.md).
//
//   node scripts/release/publish-feed.mjs --release-env <file> --github-release <json file>
//
// The release env is the KEY=value file scripts/notch/release.sh writes; the
// GitHub JSON is `gh release view --json body,publishedAt,isPrerelease,tagName`.
// Everything here is public to anyone with the link: the store is Public.
// Without a Blob token, or with a zip Sparkle didn't sign, it skips with a
// notice and exits 0, so a fork or a run with no secrets stays green.
import { createReadStream, readFileSync, appendFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { put, head, copy, BlobNotFoundError } from '@vercel/blob'
import { parseNotes, notesMarkdown } from './notes.mjs'
import { enclosureOf, itemsOf, upsertItem } from './appcast.mjs'
import { releaseEntry, upsertRelease } from './feed.mjs'
import { upsertLatest } from './latest.mjs'

const SITE = 'https://luna-sigma-nine.vercel.app' // AppLinks' address
const DIR = 'updates'
const DOWNLOAD = `${SITE}/download/beta`

/** `KEY=value` lines; blank lines and anything without `=` are skipped. */
export function parseReleaseEnv(text) {
  return Object.fromEntries(String(text).split('\n').filter((l) => l.includes('=')).map((l) => {
    const at = l.indexOf('=')
    return [l.slice(0, at).trim(), l.slice(at + 1).trim()]
  }))
}

/** A blob's `head` (url, size, etag), or null when Blob has none. Any other failure throws. */
async function stat(blob, pathname, token) {
  try {
    return await blob.head(pathname, { token })
  } catch (e) {
    if (e instanceof BlobNotFoundError) return null
    throw e
  }
}

/**
 * A feed file and the ETag it was read at, or null when Blob has none yet.
 * `head` gives the URL; the fetch busts the CDN, which may hold the old copy
 * for up to 60 s. Any other failure throws: a feed that exists but can't be
 * read must never be replaced by one holding a single item.
 */
async function read(blob, fetch, pathname, token) {
  const meta = await stat(blob, pathname, token)
  if (!meta) return null
  const res = await fetch(`${meta.url}?t=${Date.now()}`)
  if (!res.ok) throw new Error(`Reading ${pathname} gave HTTP ${res.status}`)
  return { body: await res.text(), etag: meta.etag }
}

/** The options of a file that changes every release: a 60 s cache (Blob's minimum), written only over the copy read. */
const living = (contentType, token, etag) => ({
  access: 'public', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60, contentType, token,
  ...(etag ? { ifMatch: etag } : {}),
})

/**
 * Puts the zip, the DMG (and, for the newest beta, its latest-beta copy), then
 * the appcast, releases.json and latest.json. `release` is { version, tag,
 * build, zipPath, length, edSignature, minimumSystemVersion, prerelease,
 * publishedAt, body, dmgPath?, dmgLength? }; `blob` is { put, head, copy }
 * from @vercel/blob. Every feed write is an upsert, so a re-run of one tag
 * repairs a half-published feed. Returns the URLs and notes for the step summary.
 *
 * The versioned zip and DMG are written once. A re-run rebuilds them (new
 * bytes, and for the zip a new signature), but their URLs are cached for a
 * month: a copy fetched before would fail the new signature. So a zip the
 * feed already lists is kept, with its item's signature and length; a zip no
 * item names (a run that died between the two writes) is nobody's yet, and is
 * replaced. A DMG already there is kept, with its size.
 */
export async function publish({ blob, fetch, release, env, open = createReadStream }) {
  const token = env.BLOB_READ_WRITE_TOKEN
  const notes = []
  const download = { access: 'public', addRandomSuffix: false, allowOverwrite: true, token }

  // Read first: whether the zip is kept depends on the item the feed holds.
  const appcastPath = `${DIR}/appcast.xml`
  const appcast = await read(blob, fetch, appcastPath, token)
  const zipPath = `${DIR}/Luna-${release.version}.zip`
  const listed = (await stat(blob, zipPath, token))
    ? enclosureOf(itemsOf(appcast?.body).find((i) => i.shortVersion === release.version)?.xml)
    : null
  let enclosure
  if (listed) {
    enclosure = listed
    notes.push(`Luna-${release.version}.zip was already on Blob: kept, with its feed item's signature and length.`)
  } else {
    const zip = await blob.put(zipPath, open(release.zipPath), { ...download, contentType: 'application/zip' })
    enclosure = { url: zip.url, length: release.length, edSignature: release.edSignature }
  }

  // The DMG, for people: versioned (what latest.json names), plus, for the
  // newest beta, the latest-beta copy: a second put of the same file, or a
  // copy of the kept one. latest.json is read first: a re-run of an older
  // beta must not put its bits under the newest's name.
  let dmg = null, latest = null, held = null, latestJson = null
  if (release.dmgPath) {
    latest = await read(blob, fetch, `${DIR}/latest.json`, token)
    const dmgType = { ...download, contentType: 'application/x-apple-diskimage' }
    const dmgPath = `${DIR}/Luna-${release.version}.dmg`
    const kept = await stat(blob, dmgPath, token)
    if (kept) notes.push(`Luna-${release.version}.dmg was already on Blob: kept, with its size.`)
    dmg = kept ?? await blob.put(dmgPath, open(release.dmgPath), dmgType)
    held = latest ? JSON.parse(latest.body) : null
    latestJson = upsertLatest(held, {
      version: release.version, build: release.build, dmgUrl: dmg.url, size: kept ? kept.size : release.dmgLength,
      date: release.publishedAt, prerelease: release.prerelease,
    })
    if (release.prerelease && latestJson !== held) {
      const beta = { ...dmgType, cacheControlMaxAge: 60 }
      if (kept) await blob.copy(kept.url, `${DIR}/Luna-beta.dmg`, beta)
      else await blob.put(`${DIR}/Luna-beta.dmg`, open(release.dmgPath), beta)
    }
  } else {
    notes.push('No DMG in this release env (an older run): the DMGs and latest.json were left as they were.')
  }

  const sections = parseNotes(release.body)
  const xml = upsertItem(appcast?.body ?? null, {
    version: release.version, build: release.build, minimumSystemVersion: release.minimumSystemVersion,
    url: enclosure.url, length: enclosure.length, edSignature: enclosure.edSignature, pubDate: release.publishedAt,
    prerelease: release.prerelease, notes: notesMarkdown(sections), notesLink: `${SITE}/changelog`,
  })
  const feed = await blob.put(appcastPath, xml, living('application/xml', token, appcast?.etag))

  const releasesPath = `${DIR}/releases.json`
  const releases = await read(blob, fetch, releasesPath, token)
  const json = upsertRelease(releases ? JSON.parse(releases.body) : null, releaseEntry({
    version: release.version, tag: release.tag, date: release.publishedAt, prerelease: release.prerelease,
    build: release.build, sections,
  }))
  await blob.put(releasesPath, `${JSON.stringify(json, null, 2)}\n`, living('application/json', token, releases?.etag))

  // Last, so /download/beta never names a DMG whose feed item isn't up yet.
  // An older re-run changes nothing in it (upsertLatest hands back the copy read), so nothing is written.
  if (latestJson && latestJson !== held) {
    await blob.put(`${DIR}/latest.json`, `${JSON.stringify(latestJson, null, 2)}\n`, living('application/json', token, latest?.etag))
  }

  return { zipUrl: enclosure.url, appcastUrl: feed.url, dmgUrl: dmg?.url ?? null, notes }
}

/** The step summary's lines for a published release. */
export function summaryLines(release, out) {
  return [
    `Feed: Luna ${release.version} (${release.build})${release.prerelease ? ', beta channel' : ''} in ${out.appcastUrl}. Zip: ${out.zipUrl}`,
    ...(out.dmgUrl ? [`DMG: ${out.dmgUrl}. Download page: ${DOWNLOAD}`] : []),
    ...out.notes,
  ]
}

/** Why this run can't publish, or null. */
function skipReason(env, releaseEnv) {
  if (!env.BLOB_READ_WRITE_TOKEN) return 'BLOB_READ_WRITE_TOKEN is not set'
  if (!releaseEnv.ED_SIGNATURE || !releaseEnv.LENGTH) return 'the zip has no Sparkle signature (SPARKLE_ED_PRIVATE_KEY is not set)'
  return null
}

function summary(env, line) {
  if (env.GITHUB_STEP_SUMMARY) appendFileSync(env.GITHUB_STEP_SUMMARY, `${line}\n`)
}

async function main(argv, env) {
  const arg = (name) => { const at = argv.indexOf(name); return at >= 0 ? argv[at + 1] : undefined }
  const releaseEnvPath = arg('--release-env')
  const githubPath = arg('--github-release')
  if (!releaseEnvPath || !githubPath) {
    console.error('usage: publish-feed.mjs --release-env <file> --github-release <json file>')
    return 2
  }
  // The token is checked before anything is read: a run without secrets has no release.env either.
  const releaseEnv = env.BLOB_READ_WRITE_TOKEN ? parseReleaseEnv(readFileSync(releaseEnvPath, 'utf8')) : {}
  const reason = skipReason(env, releaseEnv)
  if (reason) {
    console.log(`::notice::Feed not published: ${reason}`)
    summary(env, `Feed not published: ${reason}.`)
    return 0
  }
  const gh = JSON.parse(readFileSync(githubPath, 'utf8'))
  const release = {
    version: releaseEnv.VERSION, tag: gh.tagName, build: Number(releaseEnv.BUILD), zipPath: releaseEnv.ZIP,
    length: Number(releaseEnv.LENGTH), edSignature: releaseEnv.ED_SIGNATURE, minimumSystemVersion: releaseEnv.MIN_SYSTEM,
    prerelease: !!gh.isPrerelease, publishedAt: gh.publishedAt, body: gh.body,
    dmgPath: releaseEnv.DMG || undefined, dmgLength: releaseEnv.DMG_LENGTH ? Number(releaseEnv.DMG_LENGTH) : undefined,
  }
  const out = await publish({ blob: { put, head, copy }, fetch: globalThis.fetch, release, env })
  for (const line of summaryLines(release, out)) summary(env, line)
  return 0
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exitCode = await main(process.argv.slice(2), process.env)
}
