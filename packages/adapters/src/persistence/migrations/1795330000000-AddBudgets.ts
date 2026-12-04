import { MigrationInterface, QueryRunner } from "typeorm";

/** A person's ceilings, over the environment's: a project's (a calendar month) and the day's (`today`). A ticket's is on its card (RFC 0014). */
export class AddBudgets1795330000000 implements MigrationInterface {
    name = 'AddBudgets1795330000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "budgets" ("scope" text NOT NULL, "id" text NOT NULL, "limit_usd" numeric(14,4), "rev" integer NOT NULL DEFAULT 1, "updated_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), PRIMARY KEY ("scope", "id"))`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "budgets"`);
    }
}
