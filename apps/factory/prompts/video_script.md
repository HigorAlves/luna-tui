# Video script: write the script and the timeline of the film

Write the script and the timeline of a narrated film of this change. Give both in your answer: the machine writes `script.md` and `timeline.json` from it. `/work` is the repository. It is read-only.

## Inputs

### Ticket
{{task.title}}

What the ticket asked, as the record has it:
{{task.record}}

### What the Evidence Pack will say
{{context.video.pack}}

### Scenarios to show
The approved scenarios. Make one `demo` scene for each one, with the title copied without a change.
{{context.video.scenarios}}

### What the browser run did
The `steps.jsonl` lines of the run, then its chapters:
{{context.video.steps}}

{{context.video.chapters}}

### Target
The target that the film is recorded against:
{{context.video.target}}

### Problems to correct
A person or the machine found these problems in an earlier film:
{{context.video.fixCards}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Use the `video-script` skill. It gives the timeline shape and the rules that the machine checks.
2. Plan a hook scene, one `demo` scene for each scenario above, and an end scene. Aim for 45 to 120 seconds.
3. If the list under "Problems to correct" is not empty, correct each problem in it.
4. Write the script in markdown and the timeline as the JSON object of the skill.
   - Set `meta.clock` to `"voice"`.
   - Set `meta.commit` to the commit in the Evidence Pack section.
5. Answer.

## Rules
- The limit of the film is {{context.video.budgetS}} seconds. Do not exceed it.
- Take the facts from the scenarios, the steps and the Evidence Pack above. Do not invent a figure.
- If the inputs do not support a scene, or the scenario list is empty, escalate.
- When you escalate, also give `script: ""`, `timeline` as `{}`, `facts: []` and `durationEstimateS: 0`.

## Answer
- Answer `{script, timeline, facts, durationEstimateS}`.
- Set `facts` to the same list as `timeline.facts`.
- Set `durationEstimateS` to `timeline.meta.dur`.
