import { describe, expect, it } from "vitest";

import { TEXT_FILE_LIMIT, isTextLike, textFileRefusal } from "../text-file.ts";

describe("isTextLike", () => {
  it("accepts a text mimetype whatever the name, in any letter case", () => {
    expect(isTextLike("notes", "text/plain")).toBe(true);
    expect(isTextLike("notes.bin", "Text/Markdown")).toBe(true);
  });

  it("accepts a generic mimetype when the extension is md, markdown, txt or csv", () => {
    for (const name of ["a.md", "a.markdown", "a.TXT", "a.csv"]) expect(isTextLike(name, "application/octet-stream"), name).toBe(true);
  });

  it("refuses any other file, and an extension that is only a part of the name", () => {
    for (const name of ["a.pdf", "a.md.exe", "mdfile", "a.mdx"]) expect(isTextLike(name, "application/octet-stream"), name).toBe(false);
  });
});

describe("textFileRefusal", () => {
  it("refuses a file that is not text before it looks at the size", () => {
    expect(textFileRefusal("a.pdf", "application/pdf", 10)).toBe("a.pdf is not a text file (md, txt or csv)");
  });

  it("allows a file of exactly the limit and refuses one byte more", () => {
    expect(textFileRefusal("a.txt", "text/plain", TEXT_FILE_LIMIT)).toBeNull();
    expect(textFileRefusal("a.txt", "text/plain", TEXT_FILE_LIMIT + 1)).toBe("a.txt is over 1 MB");
  });

  it("allows a text file of unknown size", () => {
    expect(textFileRefusal("a.txt", "text/plain", null)).toBeNull();
  });
});
