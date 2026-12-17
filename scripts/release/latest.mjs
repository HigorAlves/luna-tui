// latest.json, what the site's /download/beta reads (luna-notch's site/src/lib/download.ts):
//   { schema: 1, beta: { version, build, dmgUrl, size, date } | null, stable: … | null }
// `dmgUrl` is always the versioned DMG, never the latest-beta copy, which the
// CDN may hold stale for up to 60 s. `beta` is the newest pre-release only: a
// stable build follows the stable channel, so handing one out as "the beta"
// would cut its user off from betas.

const parse = (version) => {
  const [core, pre] = String(version).split('-')
  return { core: core.split('.').map(Number), pre: pre ? Number(pre.split('.').at(-1)) : null }
}

/** Semver order for Luna's versions (x.y.z and x.y.z-beta.n): a pre-release sits below its release. */
function compareVersions(a, b) {
  const x = parse(a), y = parse(b)
  for (let i = 0; i < 3; i++) if (x.core[i] !== y.core[i]) return x.core[i] - y.core[i]
  if (x.pre === y.pre) return 0
  if (x.pre === null) return 1
  if (y.pre === null) return -1
  return x.pre - y.pre
}

/** Whether `a` is newer than `b`: the higher build, then the higher version. Anything beats nothing. */
export function newer(a, b) {
  if (!b) return true
  if (Number(a.build) !== Number(b.build)) return Number(a.build) > Number(b.build)
  return compareVersions(a.version, b.version) > 0
}

/**
 * latest.json with `entry` ({ version, build, dmgUrl, size, date, prerelease })
 * in its slot, if it is that slot's newest or the same version again (a re-run
 * of that tag). An older one leaves `json` as it is, the same object.
 */
export function upsertLatest(json, entry) {
  const current = json ?? { schema: 1, beta: null, stable: null }
  const slot = entry.prerelease ? 'beta' : 'stable'
  const held = current[slot]
  if (held && held.version !== entry.version && !newer(entry, held)) return json ?? current
  const { version, build, dmgUrl, size, date } = entry
  return { schema: 1, beta: current.beta, stable: current.stable,
    [slot]: { version, build: Number(build), dmgUrl, size: Number(size), date: new Date(date).toISOString() } }
}
