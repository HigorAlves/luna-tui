# Decompose: propose the children of a split

One change is too big for one pull request. Propose how to cut it into smaller changes. A script checks your list, and a person approves it before anything is made.

## Inputs

### Project context
{{context.projectContext}}

{{> project-context}}

### The change, the limits and what was wrong on a later round
{{context.split}}

## Procedure
1. Propose from 2 children up to the maximum number above.
2. On a later round, correct what the checks of the machine and the note say was wrong.
   - A line that says the split check "was not sure" is a doubt, not a defect. Change only a child that fails.
3. Answer with the whole list on every round: the children that you changed and the children that you kept. An answer that holds only the child you changed is refused.
4. When the plan's steps are given, cut along them where you can.

## The order of the children
Set `depends_on` so that the children can merge one at a time and nothing is unsafe in between.
- A safeguard merges before the thing that it guards against. Examples of safeguards: a child that stops email, turns off a connection or closes a login. A child that can expose people or data names each safeguard for them in `depends_on`.
- The child that switches the change on (a schedule, a trigger, a deploy, a flag) is the last one. It names in `depends_on` each child that must be there first.
- Each child is proven by tests of its own, with fakes or fixtures where it needs another system. A check that needs a real environment is in the last child.

## Rules
- {{> no-tools-stage}}
- Each child fits in the target size and is never over the hard limit.
- Each child can be shipped and tested alone, after the children that it names in `depends_on` are merged.
- `depends_on` holds the positions of other children in your list, counted from 1. A child does not depend on itself. The dependencies do not form a cycle.
- Each criterion id of the original is in the `covers` of exactly one child. Each part of the work is in exactly one child.
- A child names no branch and no base: the machine decides those.
- When the change gives `repos`, the change spans those repositories. Make one child for each repository that the change touches, and set its `repo` to that `owner/name`. A child changes only its own repository.
  - Every child sets `repo`. Choose it from each repository's stack and folders in the list, and from the plan's files. A file under a folder that only one repository has is in that repository. The script sends back a child with no `repo` whose files name no repository. It also sends back a child whose files are all in another repository.
  - Put the shared contract (the endpoint, the payload, the names) in the goal and the criteria of each child that uses or provides it.
  - The child that uses a contract names the child that provides it in `depends_on`.
- When the change gives no `repos`, leave `repo` out.
- Give each child at least 20 words in its `title`, `goal` and `acceptance_criteria` together. The script refuses a shorter child.

## Answer
- `children[]`: the whole list, one entry for each child, each with:
  - `title`, `goal`;
  - `acceptance_criteria`: from 1 to 10;
  - `covers`: the criterion ids of the original that the child covers;
  - `files_hint`: paths from the files above. Write `[]` when you have none;
  - `est_loc`: your estimate of the lines that the child adds and removes;
  - `depends_on`: as the rules say. Write `[]` when the child waits for none;
  - `order`: the position at which the child is built, from 1.
  - `repo`: only when the change gives `repos`. One of them.
- `notes`: optional, 1000 characters or fewer.
