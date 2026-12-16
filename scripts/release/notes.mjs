// A GitHub release body, as release.config.mjs's notes generator writes it,
// into plain sections for the feed and the site: the emoji headings become
// titles, and links into the private repo (commits, issues, compare) are
// stripped, because the public can't open them.

// Breaking changes are not a commit type: the preset writes them under its own
// heading, before every type, from a BREAKING CHANGE footer. Testers must see
// them, so they stay, and stay first.
export const BREAKING = { id: 'breaking', title: 'Breaking Changes', heading: '⚠ BREAKING CHANGES' }

// The sections, breaking changes first, then the visible types in
// release.config.mjs's order. `heading` is the exact section name there;
// feed.test.mjs checks the two lists stay the same.
export const SECTIONS = [
  BREAKING,
  { id: 'features', title: 'Features', heading: '🚀 Features' },
  { id: 'fixes', title: 'Bug Fixes', heading: '🐛 Bug Fixes' },
  { id: 'perf', title: 'Performance Improvements', heading: '⚡ Performance Improvements' },
  { id: 'reverts', title: 'Reverts', heading: '🔄 Reverts' },
  { id: 'refactor', title: 'Code Refactoring', heading: '📦 Code Refactoring' },
  { id: 'docs', title: 'Documentation', heading: '📚 Documentation' },
]

/** One bullet's text without links: ` ([abc1234](…))` goes, `[#20](…)` → `#20`. */
function plain(text) {
  return text
    .replace(/ \(\[[0-9a-f]{7,40}\]\([^)]*\)\)/g, '')
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
    .trim()
}

/** The section a `### ` heading names; the breaking one with or without its emoji. */
function sectionOf(heading) {
  return SECTIONS.find((s) => s.heading === heading)
    ?? (/^(?:\p{Extended_Pictographic}\uFE0F?\s*)?BREAKING CHANGES?$/u.test(heading) ? BREAKING : null)
}

/** `[{ id, title, items: [{ scope?, text }] }]`, in SECTIONS order, empty ones left out. */
export function parseNotes(md) {
  const found = new Map()
  let current = null
  for (const line of String(md ?? '').split('\n')) {
    const heading = line.match(/^### (.+)$/)
    if (heading) {
      current = sectionOf(heading[1].trim())
      if (current && !found.has(current.id)) found.set(current.id, [])
      continue
    }
    if (/^#{1,2} /.test(line)) current = null
    if (!current) continue
    const bullet = line.match(/^[*-] (.+)$/)
    const items = found.get(current.id)
    if (!bullet) {
      // A breaking note's footer can run over several lines: the preset writes
      // the rest under its bullet, unindented. They join the bullet's text.
      const last = items.at(-1)
      if (last && line.trim()) last.text = `${last.text} ${plain(line)}`
      continue
    }
    const scoped = bullet[1].match(/^\*\*([^*:]+):\*\* (.*)$/)
    items.push(scoped ? { scope: scoped[1], text: plain(scoped[2]) } : { text: plain(bullet[1]) })
  }
  return SECTIONS.filter((s) => found.get(s.id)?.length).map(({ id, title }) => ({ id, title, items: found.get(id) }))
}

/** The sections as markdown with no emoji and no links, for Sparkle's update window. */
export function notesMarkdown(sections) {
  return sections
    .map(({ title, items }) =>
      `### ${title}\n\n${items.map((i) => `- ${i.scope ? `**${i.scope}:** ` : ''}${i.text}`).join('\n')}\n`)
    .join('\n')
}
