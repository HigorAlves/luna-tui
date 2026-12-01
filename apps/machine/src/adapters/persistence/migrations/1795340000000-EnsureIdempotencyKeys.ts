import { MigrationInterface, QueryRunner } from "typeorm";

/** The answers given under an `Idempotency-Key`, per route, for 30 days (RFC 0014). A row with no status is a request whose answer was never recorded.
 *  `POST /tasks` keeps its keys on `tasks.idempotency_key`. `IF NOT EXISTS` because every area that takes keys reads this one table. */
export class EnsureIdempotencyKeys1795340000000 implements MigrationInterface {
    name = 'EnsureIdempotencyKeys1795340000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE IF NOT EXISTS "idempotency_keys" ("key" text NOT NULL, "route" text NOT NULL, "request_hash" text NOT NULL, "status" integer, "response" jsonb, "at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), PRIMARY KEY ("route", "key"))`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        // The stream's migration of the same table (AddIdempotencyKeys1795230000000) has this index; where it ran, the table goes with that one.
        const [row] = (await queryRunner.query(`SELECT to_regclass('"IDX_idempotency_keys_at"') IS NOT NULL AS found`)) as Array<{ found: boolean }>;
        if (!row!.found) await queryRunner.query(`DROP TABLE IF EXISTS "idempotency_keys"`);
    }
}
