Set `suggestion_code` only when all four conditions are true:
- The replacement has 6 lines or fewer.
- The replacement fully corrects the problem.
- The replacement is valid code and uses only names that exist at that line.
- The replacement does not rename, move or restyle code.

If one condition is false, set `suggestion_code` to null and describe the correction in `body`.
