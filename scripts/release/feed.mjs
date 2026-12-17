// releases.json, the changelog the site's /changelog renders (luna-notch's
// site/src/lib/releases.ts reads the same shape):
//   { schema: 1, releases: [{ version, tag, date (ISO), prerelease, build,
//     sections: [{ id, title, items: [{ scope?, text }] }] }] }, newest first.

/** One release's entry; `sections` come from notes.mjs's parseNotes. */
export function releaseEntry({ version, tag, date, prerelease, build, sections }) {
  return {
    version,
    tag,
    date: new Date(date).toISOString(),
    prerelease: !!prerelease,
    build: Number(build),
    sections: sections.map(({ id, title, items }) => ({ id, title, items })),
  }
}

/** releases.json with `entry` in it, replacing one of the same version. `json` null = new file. */
export function upsertRelease(json, entry) {
  const releases = (json?.releases ?? []).filter((r) => r.version !== entry.version)
  releases.push(entry)
  releases.sort((a, b) => b.date.localeCompare(a.date) || Number(a.prerelease) - Number(b.prerelease))
  return { schema: 1, releases }
}
