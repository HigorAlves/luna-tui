# The output of graphify affected

From `code-discovery`. Read when you read the result of `graphify affected`.

`affected` prints each node that a change reaches on one line:

```
- <symbol> [<relation>] <file>:<line>
```

- Read the cited lines before you say anything about a node.
- Some edges are `INFERRED`: the graph guessed them. A caller in the list can be wrong, and a new caller can be missing from a stale graph.
- The graph is built from the default branch of the repository, with no model. The `built at <sha>` in the prompt is that commit. A stage cannot run `extract`, `update` or `check-update`.
- Graphify is before version 1.0, and its commands change. A command that fails, exits non-zero or prints output that you cannot read means that the graph is not available for that question. Answer more slowly from the files, never from a guess.
