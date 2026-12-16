// A PR comment's words, as the machine's decisions and packs read them. A review bot writes its comments as HTML (hidden markers, icons, folded
// sections) around the words; cut at a fixed length, the raw body is often only markup, and a decision cannot tell what it asks for. Pure.

const HTML_COMMENT = /<!--[\s\S]*?-->/g;
const TAG = /<\/?[A-Za-z][^<>\n]{0,500}>/g;
const ENTITIES: ReadonlyArray<[RegExp, string]> = [
  [/&nbsp;/g, " "],
  [/&lt;/g, "<"],
  [/&gt;/g, ">"],
  [/&quot;/g, '"'],
  [/&#39;/g, "'"],
  [/&amp;/g, "&"],
];

/** The words of a comment: HTML comments and tags dropped, the common entities decoded, blank runs made one blank line. Markdown stays. */
export function readableComment(body: string): string {
  let text = body.replace(HTML_COMMENT, "").replace(TAG, "");
  for (const [entity, char] of ENTITIES) text = text.replace(entity, char);
  return text.replace(/[ \t]+$/gm, "").replace(/\n{3,}/g, "\n\n").trim();
}
