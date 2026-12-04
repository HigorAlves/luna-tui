# Postmortem: write the blameless page of one incident

Write the blameless postmortem of the incident below.

## Inputs

### Incident
The title, the severity, the service, when it started and when it was resolved. Then its timeline, and the summary of each signal that was attached to it.
{{context.postmortem.incident}}

### Breach assessment
The regimes that apply and the notification deadline of each, when there was an assessment.
{{context.postmortem.breach}}

## Procedure

1. Read the facts and the timeline.
2. If the incident is not resolved, say so in `summary`. Give no end time.
3. Write the timeline, the causes and the contributing factors with the method in your role.
4. Write the action items.
5. When the breach assessment lists regimes, write `breachNotes` with the method in your role. Else set it to `null`.

## Rules

- Keep each moment of the timeline with its time as the facts give it.
- Give an action item an owner only when the facts name one, else `null`.
- Give an action item a `due` date only when the facts give a reason for one, else `null`.

## Answer

The machine refuses an answer over these limits.
- `summary` and `impact`: 800 characters or fewer each. `impact` is who or what was affected and for how long, from the facts.
- `timeline`: 40 entries `{at, text}` or fewer. Each `text` has 300 characters or fewer.
- `rootCauses`: 5 or fewer. `contributingFactors`: 10 or fewer. Each has 400 characters or fewer.
- `actionItems`: 10 or fewer, each `{title, owner, due}`. `title` and `owner` have 120 characters or fewer. `due` is `YYYY-MM-DD`.
- `breachNotes`: 1500 characters or fewer, or `null`.
