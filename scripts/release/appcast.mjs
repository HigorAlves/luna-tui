// Luna's Sparkle appcast: one <item> per release, newest first. This script is
// the appcast's only writer (publish-feed.mjs), so upsertItem splits the file
// on its own markup instead of parsing XML: every item it reads, it wrote.
// Betas carry <sparkle:channel>beta</sparkle:channel>; a stable carries none,
// so a stable build, which allows only the default channel, never sees a beta.

const SITE = 'https://luna-sigma-nine.vercel.app' // AppLinks' address

const HEAD = `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Luna</title>
    <link>${SITE}</link>
    <description>Luna's updates</description>
    <language>en</language>
`
const TAIL = `  </channel>
</rss>
`

const text = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
const attr = (s) => text(s).replace(/"/g, '&quot;').replace(/'/g, '&apos;')
// A CDATA section can't hold `]]>`: close it between the brackets and reopen.
const cdata = (s) => `<![CDATA[${String(s).replace(/]]>/g, ']]]]><![CDATA[>')}]]>`

/**
 * One item. `item` is { version, build, minimumSystemVersion, url, length,
 * edSignature, pubDate, prerelease, notes (markdown), notesLink }.
 */
export function itemXml(item) {
  const lines = [
    `    <item>`,
    `      <title>Luna ${text(item.version)}</title>`,
    `      <pubDate>${new Date(item.pubDate).toUTCString()}</pubDate>`,
    `      <sparkle:version>${text(item.build)}</sparkle:version>`,
    `      <sparkle:shortVersionString>${text(item.version)}</sparkle:shortVersionString>`,
    `      <sparkle:minimumSystemVersion>${text(item.minimumSystemVersion)}</sparkle:minimumSystemVersion>`,
    ...(item.prerelease ? [`      <sparkle:channel>beta</sparkle:channel>`] : []),
    ...(item.notesLink ? [`      <sparkle:fullReleaseNotesLink>${text(item.notesLink)}</sparkle:fullReleaseNotesLink>`] : []),
    `      <description sparkle:format="markdown">${cdata(item.notes ?? '')}</description>`,
    `      <enclosure url="${attr(item.url)}" length="${attr(item.length)}" type="application/octet-stream" sparkle:edSignature="${attr(item.edSignature)}"/>`,
    `    </item>`,
  ]
  return lines.join('\n') + '\n'
}

/** The items of a feed this script wrote: `{ shortVersion, build, beta, xml }`. */
export function itemsOf(xml) {
  return [...String(xml ?? '').matchAll(/ {4}<item>\n[\s\S]*?\n {4}<\/item>\n/g)].map(([block]) => ({
    shortVersion: block.match(/<sparkle:shortVersionString>([^<]*)</)?.[1],
    build: Number(block.match(/<sparkle:version>([^<]*)</)?.[1]),
    beta: block.includes('<sparkle:channel>beta</sparkle:channel>'),
    xml: block,
  }))
}

const unattr = (s) => s.replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&')

/** An item's enclosure, as itemXml wrote it: `{ url, length, edSignature }`, or null. */
export function enclosureOf(itemXml) {
  const tag = String(itemXml ?? '').match(/<enclosure [^>]*\/>/)?.[0]
  if (!tag) return null
  const at = (name) => { const v = tag.match(new RegExp(` ${name}="([^"]*)"`))?.[1]; return v === undefined ? undefined : unattr(v) }
  const url = at('url'), length = at('length'), edSignature = at('sparkle:edSignature')
  return url && length && edSignature ? { url, length: Number(length), edSignature } : null
}

/**
 * The feed with `item` in it: an item of the same version is replaced, and
 * items go newest first, by build, then a stable before the beta it came
 * from (a promoted stable has its beta's build number). `xml` null = new feed.
 */
export function upsertItem(xml, item) {
  const items = itemsOf(xml).filter((i) => i.shortVersion !== item.version)
  items.push({ shortVersion: item.version, build: Number(item.build), beta: !!item.prerelease, xml: itemXml(item) })
  items.sort((a, b) => b.build - a.build || Number(a.beta) - Number(b.beta))
  return HEAD + items.map((i) => i.xml).join('') + TAIL
}
