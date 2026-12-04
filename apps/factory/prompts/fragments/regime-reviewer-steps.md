1. Read the diff. Before you write a finding, read the file around the changed lines.
2. Write one finding for each problem that the diff adds. Give `path`, `line` (in the new file), `severity`, `title`, `body`, `confidence`, `regime`, `clause` and `control`.
3. `control` is the path of a control page in your message, or `null`. Do not invent a control.
4. Use `security` only when the diff makes a violation likely. Use `suggestion` for a preference. Use `question` when you cannot tell.
5. Drop a finding when your confidence is less than 0.8.
6. An empty list is a correct answer.
