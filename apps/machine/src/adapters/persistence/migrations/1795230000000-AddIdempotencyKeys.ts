import { MigrationInterface, QueryRunner } from "typeorm";

/** One table of `Idempotency-Key`s for every POST that creates or sends (RFC 0015): the hash of the whole request and
 *  the answer it got. A row with no `status` is a request whose answer was never recorded. Kept 30 days. `POST /tasks`
 *  keeps its own (`tasks.idempotency_key`). */
export class AddIdempotencyKeys1795230000000 implements MigrationInterface {
    name = 'AddIdempotencyKeys1795230000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "idempotency_keys" ("key" text NOT NULL, "route" text NOT NULL, "request_hash" text NOT NULL, "status" integer, "response" jsonb, "at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), PRIMARY KEY ("route", "key"))`);
        await queryRunner.query(`CREATE INDEX "IDX_idempotency_keys_at" ON "idempotency_keys" ("at")`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "idempotency_keys"`);
    }

}
