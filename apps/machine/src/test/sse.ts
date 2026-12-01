// Reads a Server-Sent Events answer into a list, for tests.
export type SseMessage = { event: string; id?: string } & Record<string, unknown>;

/** Opens the stream and collects every message it sends until `close`. `ended` resolves when the server closes it. */
export function sse(open: () => Response | Promise<Response>): { messages: SseMessage[]; close: () => Promise<void>; ended: Promise<void> } {
  const messages: SseMessage[] = [];
  let reader: ReadableStreamDefaultReader<Uint8Array> | undefined;
  const ended = (async () => {
    const response = await open();
    if (!response.body) throw new Error(`no stream: ${response.status}`);
    reader = response.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    for (;;) {
      const { value, done } = await reader.read();
      if (done) return;
      buffer += decoder.decode(value, { stream: true });
      for (let cut = buffer.indexOf("\n\n"); cut >= 0; cut = buffer.indexOf("\n\n")) {
        const block = buffer.slice(0, cut);
        buffer = buffer.slice(cut + 2);
        const id = /^id: (.*)$/m.exec(block)?.[1];
        messages.push({ ...(JSON.parse(/^data: (.*)$/m.exec(block)?.[1] ?? "{}") as object), event: /^event: (.*)$/m.exec(block)?.[1] ?? "message", ...(id === undefined ? {} : { id }) });
      }
    }
  })().catch(() => {});
  return { messages, ended, close: async () => void (await reader?.cancel().catch(() => {}), await ended) };
}

export async function until(check: () => boolean | Promise<boolean>, what: string, ms = 3000): Promise<void> {
  const deadline = Date.now() + ms;
  while (!(await check())) {
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
}
