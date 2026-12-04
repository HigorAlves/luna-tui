Each step is `{description, files[], done_when[], est_loc, needs[]}`; `title` is optional. A step is one change that can be committed alone.
- `files`: name each file that the step changes, as a path from the repository root. Write a file or a directory that the step creates as `{path, new: true}`. Name a directory only when the step creates it, and write it without a slash at its end. Do not write a glob (`*`, `?`, `{}`), an absolute path or `..`. Brackets and parentheses are part of a name: write `app/[team]/page.tsx` as it is.
- `done_when`: write lines that a check can fail. For each criterion, one step has a `done_when` line that contains the full text of the criterion.
- `est_loc`: your estimate of the lines that the step adds and removes, tests included. The machine adds the estimates of all steps and compares the sum with the size limit of the repository.

Do not write `slices` and do not write ids.
