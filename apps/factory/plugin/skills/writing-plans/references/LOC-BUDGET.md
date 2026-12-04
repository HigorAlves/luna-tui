# Estimating est_loc

From `writing-plans`. Read when you write the `est_loc` of a step.

`est_loc` is your estimate of the lines that the step adds plus the lines that it deletes, tests included. Lockfiles, generated code, snapshots and migrations do not count. A start for the estimate:

```
est_loc ≈ (new_files * 80) + (modified_files * 30) + boilerplate_test_lines
```

Raise the estimate for a file that is known to be large (config, fixtures). Lower it for a change of one line.

When the prompt names a code graph, `graphify affected "<symbol>" --depth 2` lists the callers of a symbol that you change. Count about 30 lines for each caller that you must change. Read each caller first: the graph gives leads, not proof.

The machine adds the estimates of all steps and compares the sum with the size limit of the repository.
