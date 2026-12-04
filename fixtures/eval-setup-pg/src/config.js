export function databaseConfig(env = process.env) {
  const raw = env.DATABASE_URL;
  if (!raw) throw new Error("DATABASE_URL is not set: copy .env.example to .env");
  const url = new URL(raw);
  return {
    host: url.hostname,
    port: Number(url.port || 5432),
    user: decodeURIComponent(url.username),
    database: url.pathname.replace(/^\//, ""),
  };
}
