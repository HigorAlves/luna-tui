// A PR's title becomes its squash commit's subject, which decides whether the
// merge cuts a beta (release.config.mjs) and how it reads in the notes. This
// holds it to Conventional Commits: a known type, an optional lowercase kebab
// scope, then ": " and a subject. No `!`: release.config.mjs ignores it, and a
// major is made only on purpose, with a BREAKING CHANGE: footer typed into the
// squash commit's body at merge time (docs/notch/RELEASING.md).
//
//   PR_TITLE='feat(snapping): …' node scripts/release/pr-title.mjs
//
// No dependencies, so .github/workflows/pr-title.yml runs it with no install.
import { fileURLToPath } from 'node:url'

// The types release.config.mjs names: the first five cut a release.
export const TYPES = ['feat', 'fix', 'perf', 'refactor', 'revert', 'docs', 'chore', 'test', 'ci', 'build', 'style']

const VALID = /^(?<type>[a-z]+)(\((?<scope>[a-z0-9-]+)\))?: (?<subject>\S.*)$/
// Looser than VALID, only to say what is wrong with a title that fails it.
const SHAPE = /^(?<type>[^\s(:!]+)(\((?<scope>[^)]*)\))?(?<bang>!)?:(?<space> ?)(?<subject>.*)$/

/** The owner's guide, its PR titles section: pr-title.test.mjs checks the file and the heading exist. */
export const GUIDE = 'https://github.com/HigorAlves/luna-tui/blob/main/docs/notch/RELEASING.md#pr-titles'

/** `{ ok: true, reason: null }`, or `{ ok: false, reason }` saying what to fix. */
export function check(title) {
  title = String(title ?? '').trim()
  if (VALID.test(title) && TYPES.includes(title.match(VALID).groups.type)) return { ok: true, reason: null }
  const shape = title.match(SHAPE)
  const fail = (reason) => ({ ok: false, reason })
  if (!shape || !/^[a-z]+$/.test(shape.groups.type)) return fail('no Conventional Commit type: start with a type, like "feat: …"')
  const { type, scope, bang, space, subject } = shape.groups
  if (!TYPES.includes(type)) return fail(`unknown type "${type}"`)
  if (scope !== undefined && !/^[a-z0-9-]+$/.test(scope)) return fail(`the scope "${scope}" must be lowercase kebab, like "snapping" or "agents-window"`)
  if (bang) return fail('no "!": it bumps nothing here. A major is made only on purpose, by typing a BREAKING CHANGE: footer into the squash commit\'s body when you merge')
  if (!subject.trim()) return fail('empty subject after the colon')
  if (!space) return fail('it needs a space after the colon, like "feat: subject"')
  return fail('the subject must start right after ": "')
}

function main() {
  if (process.env.PR_TITLE === undefined) {
    console.error('pr-title: PR_TITLE is not set')
    return 1
  }
  const { ok, reason } = check(process.env.PR_TITLE)
  if (ok) {
    console.log(`PR title is a Conventional Commit: ${process.env.PR_TITLE}`)
    return 0
  }
  console.log(`::error title=PR title::${reason}`)
  console.error(`The PR title "${process.env.PR_TITLE}" is not a Conventional Commit: ${reason}.

It becomes the squash commit, which decides the next beta and its notes. Write it as
  <type>(<scope>): <subject>
with <type> one of ${TYPES.join(', ')}; the scope (lowercase kebab) is optional, and there is no !.
See docs/notch/RELEASING.md: ${GUIDE}`)
  return 1
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.exitCode = main()
