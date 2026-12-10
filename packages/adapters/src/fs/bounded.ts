// The bounded reads of a folder a container writes (see `@hardness/application/shared`'s bounded-read): re-exported here so the fs port keeps its methods.
import { createHash } from "node:crypto";

import { copyRegularFile, openRegular, readRegularFile } from "@hardness/application/shared";

export { copyRegularFile, openRegular, readRegularFile };

/** The first `maxBytes` of a regular file, and whether there was more. Throws for a link, a FIFO or anything else. A file over the cap is not an error. */
export async function readRegularHead(path: string, maxBytes: number): Promise<{ text: string; truncated: boolean }> {
  const { handle, size } = await openRegular(path);
  try {
    const want = Math.min(size, maxBytes);
    const buffer = Buffer.alloc(want);
    let read = 0;
    while (read < want) {
      const { bytesRead } = await handle.read(buffer, read, want - read, read);
      if (bytesRead === 0) break;
      read += bytesRead;
    }
    return { text: buffer.subarray(0, read).toString("utf8"), truncated: size > maxBytes };
  } finally {
    await handle.close();
  }
}

/** The first and the last `maxBytes` of a regular file. A file of at most twice the cap is read whole, so `gap` is false and `head` plus `tail` is the file. Beyond that the middle is skipped and `gap` is true. Throws for a link, a FIFO or anything else. */
export async function readRegularEnds(path: string, maxBytes: number): Promise<{ head: Buffer; tail: Buffer; gap: boolean }> {
  const { handle, size } = await openRegular(path);
  try {
    const readAt = async (start: number, want: number): Promise<Buffer> => {
      const buffer = Buffer.alloc(want);
      let read = 0;
      while (read < want) {
        const { bytesRead } = await handle.read(buffer, read, want - read, start + read);
        if (bytesRead === 0) break;
        read += bytesRead;
      }
      return buffer.subarray(0, read);
    };
    const headSize = Math.min(size, maxBytes);
    const head = await readAt(0, headSize);
    if (size <= maxBytes) return { head, tail: Buffer.alloc(0), gap: false };
    const gap = size > 2 * maxBytes;
    const tailStart = gap ? size - maxBytes : headSize;
    return { head, tail: await readAt(tailStart, size - tailStart), gap };
  } finally {
    await handle.close();
  }
}

/** The sha256 of a regular file of at most `maxBytes`, streamed from the open file (never read whole); null for a file over the cap. Throws for a link, a FIFO or anything else. */
export async function hashRegularFile(path: string, maxBytes: number): Promise<string | null> {
  const { handle, size } = await openRegular(path);
  try {
    if (size > maxBytes) return null;
    const hash = createHash("sha256");
    // Only the size that was checked is read: a file that grows after the open is not hashed past the cap.
    if (size > 0) for await (const chunk of handle.createReadStream({ autoClose: false, start: 0, end: size - 1 })) hash.update(chunk as Buffer);
    return hash.digest("hex");
  } finally {
    await handle.close();
  }
}

/** The bytes of a regular file of at most `maxBytes`; throws for a link, a FIFO or anything else, and for a file that is too big. */
export async function readRegularBytes(path: string, maxBytes: number): Promise<Buffer> {
  const { handle, size } = await openRegular(path);
  try {
    if (size > maxBytes) throw new Error(`${path} is ${size} bytes, over the ${maxBytes} byte cap`);
    const buffer = Buffer.alloc(size);
    let read = 0;
    while (read < size) {
      const { bytesRead } = await handle.read(buffer, read, size - read, read);
      if (bytesRead === 0) break;
      read += bytesRead;
    }
    return buffer.subarray(0, read);
  } finally {
    await handle.close();
  }
}
