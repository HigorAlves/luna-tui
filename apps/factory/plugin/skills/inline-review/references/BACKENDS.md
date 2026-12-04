# The review payload

Disclosed from `inline-review`. The stage never posts. After the person approves the review, the machine posts the stage's `comments[]` in one `gh api` call, with the computed event and the review body. This file shows that payload, so that you know what each comment field becomes.

```bash
gh api repos/${OWNER}/${REPO}/pulls/${PR}/reviews \
  --method POST \
  --input - <<JSON
{
  "event": "REQUEST_CHANGES",
  "body": "The review body: the summary of the stage.",
  "comments": [
    {
      "path": "src/auth.ts",
      "line": 42,
      "side": "RIGHT",
      "body": "Null deref when the token is absent. Return early.\n\n\`\`\`suggestion\nconst token = parseToken(req);\nif (!token) return res.status(401).end();\n\`\`\`"
    },
    {
      "path": "src/api.ts",
      "start_line": 118,
      "line": 120,
      "side": "RIGHT",
      "body": "User input goes into raw SQL. Use the parameters \`$1\` and \`$2\`."
    }
  ]
}
JSON
```

GitHub refuses the whole call when one comment is on a line that the diff does not change. The anchor rule in `review-contract` prevents that.
