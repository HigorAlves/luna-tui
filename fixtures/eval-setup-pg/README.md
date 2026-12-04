# eval-setup-pg

Reads its database settings from `DATABASE_URL`. For local work, `docker compose up -d` starts Postgres and `.env.example` holds the URL to copy into `.env`. `npm test` needs `DATABASE_URL` set.
