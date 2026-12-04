A credential is the name of a variable: the name after `env:` on the target line. The machine sets that variable in this container.
- In an `agent-browser` session, fill the field with `qa-fill <selector> <VARIABLE>`. `qa-fill` reads the value and fills the field.
- In a Playwright script, read the value from `process.env.<VARIABLE>`.

Do not type the value in a command. Do not read, print, log or write the value: what you type goes to the provider of your model.
