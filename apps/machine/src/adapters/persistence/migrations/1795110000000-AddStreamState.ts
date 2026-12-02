import { MigrationInterface, QueryRunner } from "typeorm";

/** The database's identity, beside `task_seq`: a client that sees another `instance_id` drops its cursor. `pruned_seq` is the highest number a prune removed. */
export class AddStreamState1795110000000 implements MigrationInterface {
    name = 'AddStreamState1795110000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "stream_state" ("only" boolean PRIMARY KEY DEFAULT true CHECK ("only"), "instance_id" uuid NOT NULL DEFAULT gen_random_uuid(), "pruned_seq" bigint NOT NULL DEFAULT 0)`);
        await queryRunner.query(`INSERT INTO "stream_state" DEFAULT VALUES`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "stream_state"`);
    }

}
