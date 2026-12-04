---
name: code-discovery
description: Use when you look for code before you plan, implement, debug or refactor. Query the read-only Graphify code graph of the repository at /graph first. Search the files when there is no graph, or when the prompt says that it is stale.
---

# Code discovery

To find the code of a change costs many tokens when you search the whole repository. The machine keeps one [Graphify](https://github.com/Graphify-Labs/graphify) code graph for each repository, built from the default branch, and mounts it read-only at `/graph`. Query the graph, then read only the places that it cites. Each step below has a fallback to a plain search of the files: the graph never blocks your work.

## The steps

1. **Find the graph.** The `Code graph:` line of your prompt names the graph file (`/graph/graphify-out/graph.json`) and says whether it is fresh. When the line says `(none...)`, or the file is missing, go to step 4. A stage never builds or updates a graph: `/graph` is read-only, and the machine builds it again when the default branch moves.
2. **Read the freshness in the prompt.** `(fresh)`: use the graph to find where things are. `(stale: ...)`: the base commit is newer than the graph. Use the graph for leads only, and search the areas that the change touches.
3. **Query first.** Answer a question about structure with the most specific verb. Always give `--graph` with the literal path: the shell does not expand variables.
   ```bash
   graphify query "where is auth wired to the database?" --graph /graph/graphify-out/graph.json --budget 1500
   graphify explain "RateLimiter" --graph /graph/graphify-out/graph.json
   graphify path "UserService" "DatabasePool" --graph /graph/graphify-out/graph.json
   graphify affected "processRefund" --depth 2 --graph /graph/graphify-out/graph.json   # who calls it: leads, not verdicts
   graphify god-nodes --graph /graph/graphify-out/graph.json
   ```
   - Then read only the cited `source_location`s.
   - When an answer has noise, raise `--budget` or ask again in the names of the graph before you stop using it.
   - Read each cited caller before you say anything about it.
   - When a verb fails or its output cannot be read, the graph is not available for that question. Go to step 4.
4. **Fallback.** Use it when there is no graph, the area is stale, or a query failed or came back empty. List the candidate files, search for the symbols, and read the code that they depend on. This is a slower path, not an error.

## Honesty

- Do not say that you used the graph when you searched the files, or the reverse.
- The graph points; the code decides. Read the cited code before you say what it does.
- Do not say "every caller is handled" from the output of the graph alone, and never from a stale graph.

[GRAPHIFY.md](references/GRAPHIFY.md) gives the output format of `affected`.
