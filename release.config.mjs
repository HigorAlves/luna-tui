// Which commits release and how the notes read, for scripts/release/cut.mjs,
// which runs these two semantic-release plugins itself: versions come from the
// tags alone (betas from main, a stable from a beta or main), with no release
// branch. The seed tag v0.1.1 made the first beta 0.2.0-beta.1. Notes and
// sections follow Foundry's config; scripts/release/notes.mjs parses what they
// produce, so a heading changed here must change there too (feed.test.mjs checks).

// A major is made only on purpose: a squash merge whose commit body you edit,
// at merge time, to carry a `BREAKING CHANGE:` footer (GitHub lets you edit
// the message then; the repo's default body is blank). Nothing else counts:
// - Foundry's plain "BREAKING" keyword is dropped, so a stray word in a body
//   can't turn 0.x into 1.0.0-beta.1;
// - the preset's breakingHeaderPattern, which reads `feat(x)!:` as breaking,
//   is replaced by one that matches nothing, so a `!` in a PR title (which
//   pr-title.mjs refuses anyway) is never a silent major. The header pattern
//   still accepts the `!`, so such a commit counts as its type.
const BREAKING_FOOTER_ONLY = {
  noteKeywords: ['BREAKING CHANGE', 'BREAKING CHANGES'],
  breakingHeaderPattern: /(?!)/,
}

export default {
  plugins: [
    [
      '@semantic-release/commit-analyzer',
      {
        preset: 'conventionalcommits',
        releaseRules: [
          { type: 'feat', release: 'minor' },
          { type: 'fix', release: 'patch' },
          { type: 'perf', release: 'patch' },
          { type: 'revert', release: 'patch' },
          { type: 'refactor', release: 'patch' },
          { type: 'docs', release: false },
          { type: 'style', release: false },
          { type: 'chore', release: false },
          { type: 'test', release: false },
          { type: 'build', release: false },
          { type: 'ci', release: false },
          { breaking: true, release: 'major' },
          { scope: 'no-release', release: false },
        ],
        parserOpts: BREAKING_FOOTER_ONLY,
      },
    ],
    [
      '@semantic-release/release-notes-generator',
      {
        preset: 'conventionalcommits',
        parserOpts: BREAKING_FOOTER_ONLY,
        // The order here is the order of the notes' sections. The preset's own
        // writer turns each type into its section, links issues and leaves out
        // the hidden types; Foundry's hand-written transform did the same but
        // dropped `hidden` (its chores still showed), so only its sorting stays.
        presetConfig: {
          types: [
            { type: 'feat', section: '🚀 Features' },
            { type: 'fix', section: '🐛 Bug Fixes' },
            { type: 'perf', section: '⚡ Performance Improvements' },
            { type: 'revert', section: '🔄 Reverts' },
            { type: 'refactor', section: '📦 Code Refactoring' },
            { type: 'docs', section: '📚 Documentation', hidden: false },
            { type: 'style', section: '💎 Styles', hidden: true },
            { type: 'chore', section: '🧹 Miscellaneous Chores', hidden: true },
            { type: 'test', section: '🧪 Tests', hidden: true },
            { type: 'build', section: '🏗️ Build System', hidden: true },
            { type: 'ci', section: '👷 CI/CD', hidden: true },
          ],
        },
        writerOpts: {
          commitsSort: ['subject', 'scope'],
          noteGroupsSort: 'title',
          notesSort: 'text',
        },
      },
    ],
    // Nothing is ever committed back to main (no CHANGELOG.md, no version
    // bump): a release is a tag and a GitHub Release only. The changelog is
    // each release's notes, and the site's /changelog reads releases.json,
    // which CI writes to Vercel Blob (scripts/release/publish-feed.mjs).
  ],
}
