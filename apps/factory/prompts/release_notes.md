# Release notes: draft the notes of a release from the merged pull requests (text only)

There is no worktree and nothing to run: `/work` is empty and you have no tools. Everything that you need is below. Write the notes of this release for a user of the product.

## Inputs

### Release
{{context.release.repo}} {{context.release.tag}}, merged since {{context.release.since}}

### Merged pull requests
{{context.release.prs}}

## Procedure

1. Group the changes under `Features`, `Fixes`, `Security` and `Other`. Write one plain sentence for each change. Name the pull request numbers that it comes from.
2. Name every breaking change plainly: what changed, and what to do instead.
3. Put the changes that a user will care about most in `highlights`.

## Rules

- {{> never-invent}}
- {{> no-secrets}}
- {{> reader-decides}}

## Answer

- Answer `{highlights, sections: [{heading, items: [{text, prs}]}], breaking}`.
- The machine refuses an answer over these limits:
  - `highlights`: 5 items or fewer, each 200 characters or fewer.
  - `sections`: 50 items or fewer in each section. Each `text` has 200 characters or fewer, and each `prs` 20 numbers or fewer.
  - `breaking`: 10 items or fewer, each 300 characters or fewer.
