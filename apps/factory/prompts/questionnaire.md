# Questionnaire: answer a security questionnaire of a customer from the wiki

Answer each question of the security questionnaire below, only from the pages that you are given.

## Inputs

### Repository and source
The repository whose wiki the pages come from, where the questionnaire came from, and who asked.
{{context.questionnaire.repo}}, from {{context.questionnaire.source}}

Asked by:
{{context.questionnaire.requester}}

### Questionnaire
The name of the file, then its questions.
{{context.questionnaire.name}}

{{context.questionnaire.markdown}}

### Policy and control pages
Each page is under a `## <path>` header.
{{context.questionnaire.policies}}

### Answer bank
The approved answers of earlier questionnaires, each under a `## <path>` header.
{{context.questionnaire.bank}}

## Procedure

1. Read each question.
2. When an approved bank answer fits the question, use it, with the method in your role.
3. Else answer from the policy and control pages.
4. When the pages do not answer the question, or answer only half of it, put the question in `unanswered` with a short `why`.

## Rules

- Put each question in `answers` or in `unanswered`.
- Copy each cited path from a `##` header without a change. Do not invent a path.

## Answer

The machine refuses an answer over these limits.
- `answers[]`: 300 entries or fewer. Each is `{n, question, answer, citations, fromBank, confidence}`.
- `n`: the position of the question, counting from 1.
- `question`: the text of the question, 2000 characters or fewer. Start it with the questionnaire's own id (such as AIS-01.1) when it has one.
- `answer`: 1500 characters or fewer.
- `citations`: the page paths that the answer rests on, 10 or fewer.
- `fromBank`: the path of the bank page that you used. Set it to `null` when you used no bank answer.
- `confidence`: `high`, `medium` or `low`, as your role defines them.
- `unanswered[]`: 300 entries or fewer. Each is `{n, question, why}`. `why` has 400 characters or fewer.
