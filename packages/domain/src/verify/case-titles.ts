// Which approved case a Verify result names. The prompt prints each case as `- S3 <title> [...]`, and a model copies the line's head into the
// result's title (`S3 three units read 3 items`): matched by exact title only, such a case read as unproven, so the Evidence Pack showed it
// "not run" beside a green Verify. The same reading e2e's manifest makes of its rows (e2e-manifest.ts rowOf). Pure.

/** The scenario id a title opens with (`S3 …`, `S3: …`, `[S3] …`), or null. */
const LEADING_ID = /^\[?\s*(S\d+)\b/i;
const leadingIdOf = (text: string): string | null => LEADING_ID.exec(text)?.[1]?.toUpperCase() ?? null;
/** Case, quotes, spacing and a closing stop do not make a title another one. */
const norm = (text: string): string => text.toLowerCase().replace(/[‘’“”"'`]/g, "").replace(/\s+/g, " ").replace(/[.!;:]+$/, "").trim();

/** The approved case's title for a result title: the title itself when it is a case's; else the case whose id the title opens with; else a
 *  case whose title is equal but for case and spacing. A title that names no case keeps its words, and stays an unproven case. */
export function caseTitleOf(title: string, cases: ReadonlyArray<{ id?: string; title: string }>): string {
  const text = title.trim();
  if (cases.some((c) => c.title === text)) return text;
  const id = leadingIdOf(text);
  // A title that opens with a case's id is that case's, whatever its words.
  if (id !== null) return cases.find((c) => c.id?.toUpperCase() === id)?.title ?? text;
  return cases.find((c) => norm(c.title) === norm(text))?.title ?? text;
}
