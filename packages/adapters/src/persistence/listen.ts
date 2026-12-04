// Follows Postgres' announcements (`LISTEN luna_stream`) on a connection of its own, outside the pool, and
// connects again by itself: an announcement made meanwhile is lost, so each connection is said, and the
// listener reads what it missed.
import pg from "pg";

import type { Listen } from "@adapters/http/change-feed.ts";

export const STREAM_CHANNEL = "luna_stream";
const FIRST_RETRY_MS = 500;
const LAST_RETRY_MS = 30_000;

export function listenTo(url: string, channel: string = STREAM_CHANNEL): Listen {
  return (on) => {
    let closed = false;
    let client: pg.Client | null = null;
    let timer: NodeJS.Timeout | undefined;
    let wait = FIRST_RETRY_MS;
    const again = (dead: pg.Client) => {
      if (closed || client !== dead) return;
      client = null;
      void dead.end().catch(() => {});
      timer = setTimeout(connect, wait);
      timer.unref();
      wait = Math.min(wait * 2, LAST_RETRY_MS);
    };
    const connect = () => {
      const mine = new pg.Client({ connectionString: url, keepAlive: true, application_name: "luna-stream" });
      client = mine;
      mine.on("notification", (message) => {
        if (!closed && message.payload) on.payload(message.payload);
      });
      mine.on("error", () => again(mine));
      mine.on("end", () => again(mine));
      mine
        .connect()
        .then(() => mine.query(`listen ${pg.escapeIdentifier(channel)}`))
        .then(() => {
          if (closed) return;
          wait = FIRST_RETRY_MS;
          on.connected();
        })
        .catch(() => again(mine));
    };
    connect();
    return {
      close: async () => {
        closed = true;
        clearTimeout(timer);
        await client?.end().catch(() => {});
      },
    };
  };
}
