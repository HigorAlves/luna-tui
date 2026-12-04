---
name: qa-targets
description: The shape of a QA target line in the prompt, and how to use its credential
when_to_use: Use in the e2e stage.
---

# QA targets

The prompt lists the target. The machine chose it. A target line has this shape:

```
<name>: <base URL> (credential: env:<VARIABLE>)
```

- The part in parentheses is there only when the target has a credential.
- The credential is the name of a variable. The machine sets that variable in the container.
- Use the credential only as the prompt says. Do not print or write its value.
- When the prompt lists no target, start the dev server as the prompt says. A run on the dev server has no login.
- In `steps.md`, name the user by the target name (`as admin`). Do not write a value.
