# Recording: replay the approved scenarios and record the browser

The worktree is `/work`. It is on the branch `{{task.branch}}`.
Replay the approved scenarios against the running app, slowly, and record the browser. Mark where each scene starts.

## Inputs

### Ticket
{{task.title}}

### Scenarios
The approved scenarios. The scene ids are in the timeline. The titles are copied without a change.
{{context.video.scenarios}}

### Steps of the browser run
The steps to replay, one JSON object on each line:
{{context.video.steps}}

Chapters of that run:
{{context.video.chapters}}

### Target
Target: {{context.video.target}}

A credential on the target line is the name of a variable. The machine puts its value in the environment of the run. In the spec, read it from `process.env.<VARIABLE>`. Do not type, print or log the value. Do not write it into a file or a caption.

### Pacing
The voice is made at the same time as your recording, so there is no narration yet. Hold each scene for its planned length with `narration.durationFor(scene)`. The machine aligns the recording to the voice later.

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Use the `demo-recording` skill. Probe the target with `curl -sf <base URL>`. When the target is `(none)`, start the dev server from the `dev` or `start` script of `package.json`.
2. Write the demo spec under `e2e/demo/`. Use the fixture as the skill says.
3. The machine sets the two variables of the fixture: `LUNA_TIMELINE` is `/video-job/timeline.json` and `LUNA_TIMING` is `/out/files/video/timing.json`. The job folder `/video-job` is read-only. Its `timeline.json` has the scene ids and their planned lengths.
4. Record into `/out/files/video/`. The recording must be `/out/files/video/recording.webm`.
5. Answer.

## Rules
- Write only under `e2e/demo/` and `/out/files/video/`.
- If a step cannot be replayed (the app does not start, a selector is gone, the target does not answer), escalate. Do not fake a recording.
- When you escalate, also give `timing` as `{marks: []}`, `recordingPath: ""` and `scenesRecorded: []`.

## Answer
- Answer `{timing: {marks: [{scene, t}]}, recordingPath, scenesRecorded}`.
- `timing.marks` are the marks as `timing.json` has them.
- `recordingPath` is `/out/files/video/recording.webm`.
- Set `scenesRecorded` to the scene ids that you recorded.
