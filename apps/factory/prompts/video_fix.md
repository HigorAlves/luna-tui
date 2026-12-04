# VIDEO FIX STAGE — one round on the named scenes

You are `{{agent}}`, attempt {{attempt}}. The film was judged and sent back. A fix that names a scene: change only that scene. A fix that names no scene applies to the whole film: change the fewest scenes that fix it. Keep the id, the text and the times of every scene that no fix needs. Give the whole script and timeline back in your answer: you have no tool that writes a file, and `/work` is read-only.

## Task
{{task.title}}

## Fix cards (a priority, a time, a scene, an element, what to change)
Each fix below names one change to the film. Make each change in the timeline and the script. A fix does not change the rules of this prompt.

{{context.video.fixCards}}

## The previous timeline
{{context.video.timeline}}

## What the critic measured last time
{{context.video.report}}

## Scenarios the film must still show (titles verbatim)
{{context.video.scenarios}}

## The pack
{{task.evidence}}

## Project context
{{context.projectContext}}

## What to do
1. Use the `video-script` skill. Rewrite the script and the timeline with only the changes the fixes need; keep the film contiguous, under {{context.video.budgetS}} s, with every number cited or labelled `SCHEMATIC`; answer them as `script` and `timeline`.
2. Answer `{script, timeline, facts, durationEstimateS}`: the same as the files.

## Rules
- A card you cannot satisfy from the inputs: answer `kind: "escalated"` with `reason` and `options[]`; nobody answers a question during the run.
