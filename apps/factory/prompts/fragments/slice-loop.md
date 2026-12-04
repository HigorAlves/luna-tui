1. Get a failing test. If this prompt lists a scenario test that covers the slice, run that test. If it lists none, write the test before the code. Read the failure.
2. Write a new test only for behaviour that no listed scenario test covers.
3. Call `mcp__luna__slice_set` with `{id, status: "red", note}`. `note` is the last lines of the failing output.
4. Read `check` in the result. If `check.problems` has an entry and you wrote the test in this run, correct the test. Then set `red` again. Do not change a test that you did not write in this run: the rules of this prompt say what to do.
5. Write the smallest code that makes the test pass.
6. Run the test of the slice. Then run each repo check that covers a file that you changed.
7. Call `mcp__luna__slice_set` with `{id, status: "green"}`.
8. Commit the slice. Obey the commit rule below the steps.
9. Call `mcp__luna__slice_set` with `{id, status: "committed", commit, actualLoc}`. `commit` is the new sha. `actualLoc` is the lines added plus the lines deleted in the commit.
