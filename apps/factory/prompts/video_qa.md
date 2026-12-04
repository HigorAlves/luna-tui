# Video QA: judge the finished film

You did not write this film. Judge it from what is mounted read-only under `/evidence`. Do not edit anything.

## Inputs

### Ticket
{{task.title}}

### What the Evidence Pack will say
{{context.video.pack}}

### Scenarios that the film must show, in order
{{context.video.scenarios}}

### Contact sheets
Open each image when your engine can read images.
{{context.video.sheets}}

### Measurements
The machine measured the film. A FAIL here is a fact and a P0, whatever the sheets show. The report is also at `/evidence/qa/report.json`.
{{context.video.report}}

### Transcript
What the voice says, heard again from the final audio. Also at `/evidence/qa/transcript.txt`.
{{context.video.transcript}}

### Timeline
Also at `/evidence/timeline.json`. The real scene times of the film are in `/evidence/meta.json` under `scenes`.
{{context.video.timeline}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Use the `video-critic` skill. It gives the order of work and what each axis means.
2. Score the nine axes from 1 to 10: hook, clarity, readability, motion, rhythm, composition, continuity, truth and sync.
3. List the defects.
4. Set the verdict. Then answer.

## Rules
- The limit of the film is {{context.video.budgetS}} seconds. A film over the limit is a P0.
- If you cannot read a sheet, judge from the rest. Say in `message` what you did not see. Do not score an axis above 7 when you did not examine it.

## Answer
- Answer `{message, verdict, scores, defects, weakestScene, confidence}`.
- `message`: in two or three sentences, what stopped the film and what you could not see. No person reads it at the gate.
- `defects[]`: each has `priority` (`P0`, `P1` or `P2`), `t`, `scene`, `element`, `symptom`, `mechanism` and a `fix` that can be measured.
  - Give `t` in seconds of the finished film.
  - Give `scene` as a scene `id` from the timeline.
- `weakestScene`: the scene `id` whose defects cost the most.
- `confidence`: from 0 to 1, how sure you are of the verdict.
- `verdict`: `ship` needs every score at 8 or more, no P0 defect and a `confidence` of 0.5 or more. Else it is `one_more_pass`.
