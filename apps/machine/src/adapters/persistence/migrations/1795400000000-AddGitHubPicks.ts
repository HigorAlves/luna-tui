import { MigrationInterface, QueryRunner } from "typeorm";

/** Which GitHub account each owner and repository uses: `key` is `host/owner` or `host/owner/name`, lower case; `account` a credential's id. */
export class AddGitHubPicks1795400000000 implements MigrationInterface {
    name = 'AddGitHubPicks1795400000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "github_picks" (
            "key" text NOT NULL,
            "scope" text NOT NULL CHECK ("scope" IN ('owner', 'repo')),
            "account" text NOT NULL,
            "updated_at" timestamptz NOT NULL DEFAULT now(),
            CONSTRAINT "PK_github_picks" PRIMARY KEY ("key")
        )`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "github_picks"`);
    }

}
