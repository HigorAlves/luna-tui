import { describe, expect, it } from "vitest";

import { readableComment } from "../comment-text.ts";

describe("readableComment", () => {
  it("drops HTML comments and tags and keeps the words of a review bot's comment", () => {
    const body = '<!-- coderabbit-ai-generated:v1 -->\n\n**<picture><img src="https://x/major.svg" width="16"></picture> Major** · **Quick win**\n\n<details>\n<summary>Prompt to fix</summary>\n\nKey the groups on their amounts.\n</details>';
    expect(readableComment(body)).toBe("** Major** · **Quick win**\n\nPrompt to fix\n\nKey the groups on their amounts.");
  });

  it("decodes the entities GitHub leaves in a body", () => {
    expect(readableComment("a &lt;b&gt; &amp; c&nbsp;d &quot;e&quot; &#39;f&#39;")).toBe("a <b> & c d \"e\" 'f'");
  });

  it("leaves a person's plain comment as it is", () => {
    expect(readableComment("please rename x\n\n```ts\nconst a = b < c;\n```")).toBe("please rename x\n\n```ts\nconst a = b < c;\n```");
  });
});
