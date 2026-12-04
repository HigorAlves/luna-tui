Write the file `/out/files/qa/qa-manifest.json` with these fields:
- `verdict`.
- `target`: `{name}`, the name of the QA target that you used.
- `acceptance[]`: one row for each approved scenario. Each row has `text`, `criterion`, `result`, `evidence[]` and `note`. Copy the scenario title into `text` without a change. Set `result` to `pass`, `fail` or `partial`. In `evidence[]`, write the names of files in `/out/files/qa/`: the name only, with no folder and no `#` part. When `result` is not `pass`, write in `note` what you saw.
- `video`, only when you made a recording: set `video.file` to the file name of the recording. Write one `video.chapters[]` entry `{title, start}` for each scenario. `start` is the second in the recording where the scenario starts.
