// Atlassian Document Format, both ways. Jira stores descriptions and comments as ADF (a JSON
// tree); the machine thinks in markdown. Both directions know the same blocks (paragraphs,
// headings, nested bullet, ordered and task lists, code blocks, quotes, rules, tables) and the
// same marks (bold, italic, strike, code, links), so what one writes the other reads back.
// Reading reduces anything else (panels, mentions, statuses, media) to its words. Writing
// also makes bare urls links and `[~accountid:…]` a mention, links only http(s) and mailto
// targets, and never makes a text node with no text, which Jira refuses. Pure.

export interface AdfNode {
  type: string;
  text?: string;
  attrs?: Record<string, unknown>;
  marks?: Array<{ type: string; attrs?: Record<string, unknown> }>;
  content?: AdfNode[];
}

export interface AdfDoc {
  type: "doc";
  version: 1;
  content: AdfNode[];
}

type Marks = NonNullable<AdfNode["marks"]>;

// ---- Reading ----

/** A node's words, whatever it is. */
const words = (node: AdfNode): string => {
  switch (node.type) {
    case "text":
      return node.text ?? "";
    case "hardBreak":
      return "\n";
    case "mention":
    case "status":
      return String(node.attrs?.text ?? "");
    case "emoji":
      return String(node.attrs?.shortName ?? node.attrs?.text ?? "");
    case "date": {
      const at = new Date(Number(node.attrs?.timestamp));
      return Number.isNaN(at.getTime()) ? "" : at.toISOString().slice(0, 10);
    }
    default:
      return (node.content ?? []).map(words).join("");
  }
};

/** Code as markdown: fenced by one backtick, or two when the code holds one. */
const codeSpan = (code: string): string => (code.includes("`") ? `\`\`${code}\`\`` : `\`${code}\``);
const WRAP: Record<string, string> = { em: "_", strong: "**", strike: "~~" };
const cardLink = (url: string): string => (url ? `[${url}](${url})` : "");

/** The marks outside in: what wraps a run of nodes that share one. Code is inside them all. */
const OUTSIDE_IN = ["link", "strike", "strong", "em"] as const;

/** One inline node without its wrapping marks. */
function leaf(node: AdfNode): string {
  if (node.type === "inlineCard") return cardLink(String(node.attrs?.url ?? ""));
  if (node.type === "hardBreak") return "  \n";
  if (node.type === "text" && node.marks?.some((mark) => mark.type === "code")) return codeSpan(node.text ?? "");
  return words(node);
}

/** A mark a node carries, as one comparable value; a code node carries only a link. */
const markOf = (node: AdfNode, type: string): string | null => {
  if (type !== "link" && node.marks?.some((mark) => mark.type === "code")) return null;
  const mark = node.type === "text" ? node.marks?.find((m) => m.type === type) : undefined;
  return mark ? `${type}:${String(mark.attrs?.href ?? "")}` : null;
};

/** Inline nodes as markdown, each run that shares a mark wrapped once, its outer spaces left outside. */
function inline(nodes: AdfNode[], depth = 0): string {
  const type = OUTSIDE_IN[depth];
  if (!type) return nodes.map(leaf).join("");
  let out = "";
  for (let at = 0; at < nodes.length; ) {
    const mark = markOf(nodes[at]!, type);
    let end = at + 1;
    while (end < nodes.length && markOf(nodes[end]!, type) === mark) end += 1;
    const inside = inline(nodes.slice(at, end), depth + 1);
    const [, before = "", core = "", after = ""] = /^(\s*)([\s\S]*?)(\s*)$/.exec(inside)!;
    if (mark === null || core === "") out += inside;
    else out += type === "link" ? `${before}[${core}](${mark.slice("link:".length)})${after}` : `${before}${WRAP[type]}${core}${WRAP[type]}${after}`;
    at = end;
  }
  return out;
}

const inlines = (node: AdfNode): string => inline(node.content ?? []);
const indented = (lines: string[], pad: string): string[] => lines.map((line) => (line === "" ? "" : pad + line));

/** Blocks one after another, a blank line between them. */
const blocks = (nodes: AdfNode[]): string[] => nodes.flatMap((node, i) => (i > 0 ? ["", ...block(node)] : block(node)));

/** A block node as markdown lines. */
function block(node: AdfNode): string[] {
  const content = node.content ?? [];
  switch (node.type) {
    case "paragraph":
      return inlines(node).split("\n");
    case "heading":
      return [`${"#".repeat(Math.min(6, Math.max(1, Number(node.attrs?.level ?? 1))))} ${inlines(node)}`];
    case "bulletList":
      return content.flatMap((item) => listItem(item, "- "));
    case "orderedList": {
      const first = Number(node.attrs?.order ?? 1);
      return content.flatMap((item, i) => listItem(item, `${(Number.isFinite(first) ? first : 1) + i}. `));
    }
    case "taskList":
      return content.flatMap((item) => (item.type === "taskList" ? indented(block(item), "  ") : [`- [${item.attrs?.state === "DONE" ? "x" : " "}] ${inlines(item)}`]));
    case "codeBlock": {
      const language = typeof node.attrs?.language === "string" ? node.attrs.language : "";
      const code = words(node);
      return [`\`\`\`${language}`, ...(code === "" ? [] : code.split("\n")), "```"];
    }
    case "blockquote":
      return blocks(content).map((line) => (line === "" ? ">" : `> ${line}`));
    case "rule":
      return ["---"];
    case "blockCard":
    case "embedCard":
      return [cardLink(String(node.attrs?.url ?? ""))];
    case "mediaSingle":
    case "mediaGroup":
      return ["(attachment)"];
    case "table":
      return tableLines(content);
    default:
      return node.content && !content.every((child) => INLINE.has(child.type)) ? blocks(content) : [inlines(node) || words(node)];
  }
}

const INLINE = new Set(["text", "hardBreak", "mention", "emoji", "status", "date", "inlineCard"]);

function tableLines(rows: AdfNode[]): string[] {
  const cellText = (cell: AdfNode): string => (cell.content ?? []).map((child) => block(child).join(" ")).join(" ").replace(/\s+/g, " ").trim().replace(/(?<!\\)\|/g, "\\|");
  const lines = rows.map((row) => `| ${(row.content ?? []).map(cellText).join(" | ")} |`);
  const head = rows[0]?.content ?? [];
  if (head.length > 0 && head.every((cell) => cell.type === "tableHeader")) lines.splice(1, 0, `| ${head.map(() => "---").join(" | ")} |`);
  return lines;
}

/** A list item: its first block after the marker, the others indented under it; a list right under, anything else after a blank line. */
function listItem(item: AdfNode, marker: string): string[] {
  const [first, ...rest] = item.content ?? [];
  const pad = " ".repeat(marker.length);
  const [head = "", ...more] = first ? block(first) : [];
  const tight = new Set(["bulletList", "orderedList", "taskList", "codeBlock"]);
  return [`${marker}${head}`, ...indented(more, pad), ...rest.flatMap((child) => [...(tight.has(child.type) ? [] : [""]), ...indented(block(child), pad)])];
}

/** The markdown a document means. A string (an old wiki-markup field, or a test) is returned as is. */
export function adfToMarkdown(doc: unknown): string {
  if (doc === null || doc === undefined) return "";
  if (typeof doc === "string") return doc;
  return blocks((doc as AdfNode).content ?? [])
    .join("\n")
    .trim();
}

// ---- Writing ----

const URL = /^https?:\/\/[^\s<>()]+[^\s<>().,;:!?'"]/;
const SAFE_TARGET = /^(https?:\/\/|mailto:)/i;
const ESCAPED = /^\\([\\`*_~[\]()#+\-.!|>])/;

const textNode = (text: string, marks: Marks): AdfNode => (marks.length > 0 ? { type: "text", text, marks } : { type: "text", text });

/** One run of inline markdown as nodes; `marks` is what is already open around it. A span holds 2000 characters at most, so no text is slow to read. */
function inlineNodes(source: string, marks: Marks = []): AdfNode[] {
  const nodes: AdfNode[] = [];
  let plain = "";
  const flush = () => {
    if (plain !== "") nodes.push(textNode(plain, marks));
    plain = "";
  };
  const add = (...more: AdfNode[]) => {
    flush();
    nodes.push(...more);
  };
  /** Jira takes a code mark beside a link only. */
  const codeMarks = (): Marks => [...marks.filter((mark) => mark.type === "link"), { type: "code" }];
  const linked = marks.some((mark) => mark.type === "link");
  let at = 0;
  while (at < source.length) {
    const rest = source.slice(at);
    const before = at === 0 ? " " : source[at - 1]!;
    let m: RegExpExecArray | null;
    if (rest.startsWith("  \n") || rest.startsWith("\\\n")) {
      add({ type: "hardBreak" });
      at += rest.startsWith("\\") ? 2 : 3;
    } else if ((m = ESCAPED.exec(rest))) {
      plain += m[1]!;
      at += 2;
    } else if ((m = /^(`+)([\s\S]{0,2000}?[^`])\1(?!`)/.exec(rest))) {
      add(textNode(m[2]!, codeMarks()));
      at += m[0].length;
    } else if ((m = /^\[~accountid:([^\]\s]+)\]/.exec(rest))) {
      add({ type: "mention", attrs: { id: m[1]! } });
      at += m[0].length;
    } else if (!linked && (m = /^!?\[((?:[^[\]\\]|\\.){0,1000})\]\(([^()\s]+)\)/.exec(rest)) && SAFE_TARGET.test(m[2]!)) {
      const link = { type: "link", attrs: { href: m[2]! } };
      add(...inlineNodes(m[1] || m[2]!, [...marks, link]));
      at += m[0].length;
    } else if ((m = /^\*\*(?=\S)([\s\S]{0,2000}?\S)\*\*(?!\*)/.exec(rest)) || (m = /^__(?=\S)([\s\S]{0,2000}?\S)__(?![_\w])/.exec(rest))) {
      add(...inlineNodes(m[1]!, [...marks, { type: "strong" }]));
      at += m[0].length;
    } else if ((m = /^~~(?=\S)([\s\S]{0,2000}?\S)~~/.exec(rest))) {
      add(...inlineNodes(m[1]!, [...marks, { type: "strike" }]));
      at += m[0].length;
    } else if (!/\w/.test(before) && ((m = /^_(?=[^\s_])([\s\S]{0,2000}?[^\s_])_(?!\w)/.exec(rest)) || (m = /^\*(?=[^\s*])([^*\n]*[^\s*])\*(?![\w*])/.exec(rest)) || (m = /^_([^\s_])_(?!\w)/.exec(rest)) || (m = /^\*([^\s*])\*(?![\w*])/.exec(rest)))) {
      add(...inlineNodes(m[1]!, [...marks, { type: "em" }]));
      at += m[0].length;
    } else if (!linked && (m = URL.exec(rest))) {
      add(textNode(m[0], [...marks, { type: "link", attrs: { href: m[0] } }]));
      at += m[0].length;
    } else {
      plain += source[at]!;
      at += 1;
    }
  }
  flush();
  return nodes;
}

/** A paragraph's lines as one run: a line break is a space, two spaces or a backslash before it a hard break. */
const paragraph = (lines: string[]): AdfNode => {
  const run = lines
    .map((line, i) => {
      const last = i === lines.length - 1;
      if (last) return line.trim();
      return / {2,}$/.test(line) ? `${line.trim()}  \n` : /\\$/.test(line) ? `${line.trim()}\n` : `${line.trim()} `;
    })
    .join("");
  return { type: "paragraph", content: inlineNodes(run) };
};

const TASK = /^(\s*)[-*]\s+\[( |x|X)\](?:\s+(.*))?$/;
const BULLET = /^(\s*)[-*+](?:(\s+)(.*))?$/;
const NUMBERED = /^(\s*)(\d{1,9})[.)](\s+)(.*)$/;
const FENCE = /^(\s*)(`{3,}|~{3,})\s*([\w+#.-]*)\s*$/;
const RULE = /^\s{0,3}(?:-{3,}|\*{3,}|_{3,})\s*$/;
const HEADING = /^(#{1,6})\s+(.*?)\s*$/;
const ROW = /^\s*\|.*\|\s*$/;

type Kind = "task" | "bullet" | "ordered";
interface Marker {
  kind: Kind;
  indent: number;
  /** Where the item's own text starts; a deeper line belongs to the item. */
  content: number;
  text: string;
  order: number;
  done: boolean;
}

function markerOf(line: string): Marker | null {
  if (RULE.test(line)) return null;
  const task = TASK.exec(line);
  if (task) return { kind: "task", indent: task[1]!.length, content: task[1]!.length + 2, text: task[3] ?? "", order: 1, done: task[2] !== " " };
  const numbered = NUMBERED.exec(line);
  if (numbered) return { kind: "ordered", indent: numbered[1]!.length, content: numbered[1]!.length + numbered[2]!.length + 1 + numbered[3]!.length, text: numbered[4]!, order: Number(numbered[2]), done: false };
  const bullet = BULLET.exec(line);
  if (bullet && (bullet[2] !== undefined || /^\s*[-*+]$/.test(line))) return { kind: "bullet", indent: bullet[1]!.length, content: bullet[1]!.length + 1 + Math.max(1, bullet[2]?.length ?? 1), text: bullet[3] ?? "", order: 1, done: false };
  return null;
}

const indentOf = (line: string): number => /^\s*/.exec(line)![0].length;
const dedent = (line: string, by: number): string => line.slice(Math.min(by, indentOf(line)));

class Writer {
  private lists = 0;
  private items = 0;
  private depth = 0;

  /** The blocks of these lines; past twenty levels of nesting a line is only its words. */
  blocks(lines: string[]): AdfNode[] {
    if (this.depth >= 20) return lines.some((line) => line.trim() !== "") ? [{ type: "paragraph", content: [{ type: "text", text: lines.join(" ").trim() }] }] : [];
    this.depth += 1;
    try {
      return this.read(lines);
    } finally {
      this.depth -= 1;
    }
  }

  private read(lines: string[]): AdfNode[] {
    const out: AdfNode[] = [];
    let at = 0;
    while (at < lines.length) {
      const line = lines[at]!;
      const fence = FENCE.exec(line);
      const heading = HEADING.exec(line);
      const marker = markerOf(line);
      if (line.trim() === "") at += 1;
      else if (fence) {
        const pad = fence[1]!.length;
        let end = at + 1;
        while (end < lines.length && lines[end]!.trim() !== fence[2]) end += 1;
        const code = lines.slice(at + 1, end).map((l) => dedent(l, pad)).join("\n");
        out.push({ type: "codeBlock", attrs: fence[3] ? { language: fence[3] } : {}, content: code === "" ? [] : [{ type: "text", text: code }] });
        at = end + 1;
      } else if (RULE.test(line)) {
        out.push({ type: "rule" });
        at += 1;
      } else if (heading) {
        out.push({ type: "heading", attrs: { level: heading[1]!.length }, content: inlineNodes(heading[2]!) });
        at += 1;
      } else if (/^\s{0,3}>/.test(line)) {
        let end = at;
        while (end < lines.length && /^\s{0,3}>/.test(lines[end]!)) end += 1;
        const inner = this.blocks(lines.slice(at, end).map((l) => l.replace(/^\s{0,3}> ?/, "")));
        out.push({ type: "blockquote", content: inner.length > 0 ? inner : [{ type: "paragraph", content: [] }] });
        at = end;
      } else if (marker) {
        const [list, next] = this.list(lines, at, marker);
        out.push(list);
        at = next;
      } else if (ROW.test(line) && ROW.test(lines[at + 1] ?? "")) {
        let end = at;
        while (end < lines.length && ROW.test(lines[end]!)) end += 1;
        out.push(this.table(lines.slice(at, end)));
        at = end;
      } else {
        let end = at + 1;
        while (end < lines.length && lines[end]!.trim() !== "" && !FENCE.test(lines[end]!) && !RULE.test(lines[end]!) && !HEADING.test(lines[end]!) && !/^\s{0,3}>/.test(lines[end]!) && !markerOf(lines[end]!)) end += 1;
        out.push(paragraph(lines.slice(at, end)));
        at = end;
      }
    }
    return out;
  }

  /** A list of one kind at one indent, its items' deeper lines their own blocks; blank lines between its items keep it one list. */
  private list(lines: string[], from: number, first: Marker): [AdfNode, number] {
    const content: AdfNode[] = [];
    // Numbered before its items, so the ids run in the order they are read.
    const localId = first.kind === "task" ? `list-${++this.lists}` : "";
    let at = from;
    while (at < lines.length) {
      const marker = markerOf(lines[at]!);
      if (!marker || marker.kind !== first.kind || marker.indent < first.indent || marker.indent > first.indent + 1) break;
      const inner: string[] = [];
      at += 1;
      while (at < lines.length) {
        const line = lines[at]!;
        if (line.trim() === "") {
          // A blank line belongs to the item only when a deeper line follows it.
          let next = at;
          while (next < lines.length && lines[next]!.trim() === "") next += 1;
          if (next >= lines.length || indentOf(lines[next]!) < Math.min(marker.content, marker.indent + 2)) break;
          inner.push("");
          at += 1;
        } else if (indentOf(line) >= Math.min(marker.content, marker.indent + 2)) {
          inner.push(dedent(line, marker.content));
          at += 1;
        } else break;
      }
      if (marker.kind === "task") {
        content.push({ type: "taskItem", attrs: { localId: `item-${++this.items}`, state: marker.done ? "DONE" : "TODO" }, content: inlineNodes(marker.text.trim()) });
        // A task item holds words only: a nested task list sits beside it, anything else is words of its own.
        for (const node of this.blocks(inner)) if (node.type === "taskList") content.push(node);
        else content.at(-1)!.content!.push(...(content.at(-1)!.content!.length > 0 ? [{ type: "hardBreak" }] : []), ...this.flat(node));
      } else {
        const text = marker.text;
        const opensBlock = FENCE.test(text) || markerOf(text) !== null;
        const body = opensBlock ? this.blocks([text, ...inner]) : [paragraph(text.trim() === "" ? [""] : [text]), ...this.blocks(inner)];
        content.push({ type: "listItem", content: body });
      }
      // Past the blank lines only when the list goes on.
      let next = at;
      while (next < lines.length && lines[next]!.trim() === "") next += 1;
      const following = next < lines.length ? markerOf(lines[next]!) : null;
      if (next > at && following && following.kind === first.kind && following.indent >= first.indent && following.indent <= first.indent + 1) at = next;
    }
    if (first.kind === "task") return [{ type: "taskList", attrs: { localId }, content }, at];
    if (first.kind === "ordered") return [{ type: "orderedList", attrs: { order: first.order }, content }, at];
    return [{ type: "bulletList", content }, at];
  }

  /** A block's words as inline nodes, for a place that takes no blocks. */
  private flat(node: AdfNode): AdfNode[] {
    if (node.type === "paragraph" || node.type === "heading") return node.content ?? [];
    const said = words(node);
    return said ? [{ type: "text", text: said }] : [];
  }

  private table(lines: string[]): AdfNode {
    const cells = (line: string): string[] => line.trim().replace(/^\||\|$/g, "").split(/(?<!\\)\|/).map((cell) => cell.trim());
    const header = /^\s*\|(?:\s*:?-{3,}:?\s*\|)+\s*$/.test(lines[1] ?? "");
    const rows = header ? [lines[0]!, ...lines.slice(2)] : lines;
    return {
      type: "table",
      content: rows.map((line, i) => ({
        type: "tableRow",
        content: cells(line).map((cell) => ({ type: header && i === 0 ? "tableHeader" : "tableCell", attrs: {}, content: [paragraph([cell])] })),
      })),
    };
  }
}

/** The document a markdown text means. */
export function markdownToAdf(text: string): AdfDoc {
  const content = new Writer().blocks(text.replace(/\r\n?/g, "\n").split("\n"));
  return { type: "doc", version: 1, content: content.length > 0 ? content : [{ type: "paragraph", content: [] }] };
}
