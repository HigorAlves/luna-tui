# Decision scorecard

Generated 2026-12-10 by `pnpm eval scorecard` from `evals/baselines/<engine>/<pack>.json`. Do not edit by hand: re-run the baselines (docs/runbooks/calibrate-decisions.md).

## The rule

An engine qualifies with coverage >= 0.6 and n >= 4. The default is the qualifying engine with the highest acted-on accuracy; engines within 2 points of it tie, and a tie goes to Jev when it is among them (by far the cheapest engine), else to the cheaper one (cost per case). A pack with fewer than two engines measured keeps its current default. An engine that acted on every case and was right on every one wins outright; among several such, Jev, else the cheaper. A pack the machine reads answer by answer is read the same way on its pool of answers (at least 20 labelled). A default moves only when the winner has 8 graded cases and 6 labelled; under that it keeps its engine. A pin of the owner is never moved by any of this.

## Every baseline

| pack | engine | n | accuracy | acted-on accuracy | coverage | Brier | ECE | cost per case | p50 latency | measured at |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| already_raised | claude:haiku | 24 | 100% | 100% (89-100) | 88% | 0.004 | 0.055 | $0.0002 | 1.6s | 2026-12-04 |
| already_raised | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.013 | n/a | 3.2s | 2026-12-04 |
| already_raised | jev | 24 | 100% | 100% (89-100) | 100% | 0.001 | 0.026 | $0.0000 | 0.5s | 2026-12-04 |
| breach_assess | claude:haiku | 15 | 100% | 100% (69-100) | 40% | 0.009 | 0.087 | $0.0004 | 2.6s | 2026-12-04 |
| breach_assess | codex:luna | 15 | 83% | 83% (60-94) | 100% | 0.163 | 0.153 | n/a | 4.5s | 2026-12-04 |
| breach_assess | jev | 15 | 100% | 100% (77-100) | 60% | 0.004 | 0.053 | $0.0000 | 0.4s | 2026-12-04 |
| capacity_check | claude:haiku | 15 | 92% | 100% (77-100) | 60% | 0.062 | 0.069 | $0.0003 | 2.6s | 2026-12-04 |
| capacity_check | codex:luna | 15 | 100% | 100% (82-100) | 87% | 0.005 | 0.061 | n/a | 3.7s | 2026-12-04 |
| capacity_check | jev | 15 | 100% | n/a | 0% | 0.110 | 0.327 | $0.0000 | 0.4s | 2026-12-04 |
| ci_failure_class | claude:haiku | 48 | 93% | 95% (87-98) | 98% | 0.043 | 0.079 | $0.0002 | 1.6s | 2026-12-04 |
| ci_failure_class | codex:luna | 48 | 96% | 96% (87-99) | 100% | 0.041 | 0.033 | n/a | 3.0s | 2026-12-04 |
| ci_failure_class | jev | 48 | 98% | 100% (94-100) | 94% | 0.022 | 0.050 | $0.0000 | 0.4s | 2026-12-04 |
| comment_intent | claude:haiku | 30 | 96% | 96% (85-99) | 100% | 0.038 | 0.066 | $0.0002 | 1.5s | 2026-12-04 |
| comment_intent | codex:luna | 30 | 93% | 93% (80-98) | 100% | 0.071 | 0.059 | n/a | 3.8s | 2026-12-04 |
| comment_intent | jev | 30 | 100% | 100% (90-100) | 93% | 0.023 | 0.099 | $0.0000 | 0.4s | 2026-12-04 |
| conversation_assess | claude:haiku | 27 | 83% | 100% (69-100) | 22% | 0.126 | 0.144 | $0.0004 | 3.0s | 2026-12-04 |
| conversation_assess | codex:luna | 27 | 83% | 81% (64-91) | 78% | 0.147 | 0.111 | n/a | 4.2s | 2026-12-04 |
| conversation_assess | jev | 27 | 25% | 100% (43-100) | 7% | 0.431 | 0.527 | $0.0000 | 0.4s | 2026-12-04 |
| conversation_relation | claude:haiku | 24 | 90% | 95% (80-99) | 88% | 0.071 | 0.052 | $0.0002 | 1.7s | 2026-12-04 |
| conversation_relation | codex:luna | 24 | 95% | 95% (81-99) | 100% | 0.047 | 0.033 | n/a | 3.1s | 2026-12-04 |
| conversation_relation | jev | 24 | 86% | 79% (57-91) | 71% | 0.161 | 0.180 | $0.0000 | 0.4s | 2026-12-04 |
| coverage_check | claude:haiku | 24 | 86% | 86% (69-94) | 100% | 0.115 | 0.039 | $0.0003 | 2.8s | 2026-12-04 |
| coverage_check | codex:luna | 24 | 81% | 81% (64-91) | 100% | 0.180 | 0.173 | n/a | 4.5s | 2026-12-04 |
| coverage_check | jev | 24 | 43% | 50% (12-88) | 21% | 0.287 | 0.310 | $0.0000 | 0.4s | 2026-12-04 |
| criteria_met | claude:haiku | 24 | 95% | 100% (86-100) | 83% | 0.044 | 0.091 | $0.0002 | 1.7s | 2026-12-04 |
| criteria_met | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.011 | n/a | 3.4s | 2026-12-04 |
| criteria_met | jev | 24 | 81% | 100% (85-100) | 75% | 0.088 | 0.119 | $0.0000 | 0.4s | 2026-12-04 |
| description_met | claude:haiku | 24 | 100% | 100% (88-100) | 96% | 0.017 | 0.090 | $0.0002 | 2.6s | 2026-12-07 |
| description_met | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.009 | n/a | 3.3s | 2026-12-07 |
| description_met | jev | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.016 | $0.0000 | 0.4s | 2026-12-07 |
| e2e_failure_cause | claude:haiku | 24 | 100% | 100% (89-100) | 88% | 0.009 | 0.090 | $0.0002 | 1.5s | 2026-12-04 |
| e2e_failure_cause | codex:luna | 24 | 100% | 100% (89-100) | 88% | 0.000 | 0.010 | n/a | 3.3s | 2026-12-04 |
| e2e_failure_cause | jev | 24 | 100% | 100% (88-100) | 79% | 0.017 | 0.086 | $0.0000 | 0.4s | 2026-12-04 |
| escalation_reason | claude:haiku | 24 | 86% | 100% (77-100) | 38% | 0.176 | 0.209 | $0.0002 | 1.9s | 2026-12-04 |
| escalation_reason | codex:luna | 24 | 95% | 95% (81-99) | 100% | 0.048 | 0.040 | n/a | 3.4s | 2026-12-04 |
| escalation_reason | jev | 24 | 100% | 100% (85-100) | 63% | 0.062 | 0.150 | $0.0000 | 0.5s | 2026-12-04 |
| event_class | claude:haiku | 42 | 100% | 100% (93-100) | 86% | 0.030 | 0.138 | $0.0002 | 1.7s | 2026-12-04 |
| event_class | codex:luna | 42 | 92% | 92% (82-97) | 100% | 0.075 | 0.067 | n/a | 3.9s | 2026-12-04 |
| event_class | jev | 42 | 85% | 85% (73-92) | 100% | 0.132 | 0.095 | $0.0000 | 0.4s | 2026-12-04 |
| evidence_format | claude:haiku | 24 | 100% | 100% (89-100) | 100% | 0.011 | 0.103 | $0.0002 | 1.6s | 2026-12-04 |
| evidence_format | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.011 | n/a | 3.1s | 2026-12-04 |
| evidence_format | jev | 24 | 100% | 100% (72-100) | 29% | 0.165 | 0.360 | $0.0000 | 0.4s | 2026-12-04 |
| evidence_valid | claude:haiku | 24 | 100% | 100% (89-100) | 100% | 0.019 | 0.127 | $0.0002 | 2.4s | 2026-12-04 |
| evidence_valid | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.016 | n/a | 4.3s | 2026-12-04 |
| evidence_valid | jev | 24 | 86% | 100% (77-100) | 38% | 0.154 | 0.314 | $0.0000 | 0.4s | 2026-12-04 |
| finding_classify | claude:haiku | 24 | 71% | 71% (54-84) | 92% | 0.199 | 0.201 | $0.0002 | 1.6s | 2026-12-04 |
| finding_classify | codex:luna | 24 | 71% | 71% (54-84) | 100% | 0.272 | 0.269 | n/a | 3.3s | 2026-12-04 |
| finding_classify | jev | 24 | 43% | 60% (39-78) | 63% | 0.295 | 0.384 | $0.0000 | 0.5s | 2026-12-04 |
| finding_confirm | claude:haiku | 24 | 100% | 100% (89-100) | 88% | 0.006 | 0.070 | $0.0002 | 1.6s | 2026-12-04 |
| finding_confirm | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.013 | n/a | 3.1s | 2026-12-04 |
| finding_confirm | jev | 24 | 100% | 100% (89-100) | 88% | 0.002 | 0.046 | $0.0000 | 0.4s | 2026-12-04 |
| fix_scope | claude:haiku | 24 | 100% | 100% (86-100) | 79% | 0.069 | 0.221 | $0.0002 | 2.0s | 2026-12-04 |
| fix_scope | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.002 | 0.030 | n/a | 3.8s | 2026-12-04 |
| fix_scope | jev | 24 | 100% | 100% (82-100) | 50% | 0.172 | 0.270 | $0.0000 | 0.4s | 2026-12-04 |
| frame_privacy | claude:haiku | 24 | 100% | 100% (89-100) | 88% | 0.004 | 0.059 | $0.0002 | 1.6s | 2026-12-04 |
| frame_privacy | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.011 | n/a | 3.0s | 2026-12-04 |
| frame_privacy | jev | 24 | 100% | 100% (89-100) | 100% | 0.003 | 0.040 | $0.0000 | 0.4s | 2026-12-04 |
| guard_judge | jev | 24 | 100% | 100% (87-100) | 75% | 0.008 | 0.074 | $0.0000 | 0.4s | 2026-12-10 |
| intake_dedup | claude:haiku | 24 | 95% | 100% (87-100) | 75% | 0.043 | 0.002 | $0.0003 | 2.3s | 2026-12-04 |
| intake_dedup | codex:luna | 24 | 86% | 86% (69-94) | 100% | 0.141 | 0.140 | n/a | 3.4s | 2026-12-04 |
| intake_dedup | jev | 24 | 86% | 100% (85-100) | 63% | 0.075 | 0.097 | $0.0000 | 0.4s | 2026-12-04 |
| loop_judge | claude:haiku | 27 | 88% | 82% (63-93) | 63% | 0.134 | 0.165 | $0.0002 | 2.0s | 2026-12-04 |
| loop_judge | codex:luna | 27 | 88% | 88% (73-95) | 100% | 0.125 | 0.092 | n/a | 3.2s | 2026-12-04 |
| loop_judge | jev | 27 | 75% | 83% (65-93) | 67% | 0.159 | 0.099 | $0.0000 | 0.4s | 2026-12-04 |
| plan_check | claude:haiku | 24 | 95% | 94% (76-99) | 67% | 0.077 | 0.151 | $0.0003 | 2.5s | 2026-12-04 |
| plan_check | codex:luna | 24 | 86% | 86% (69-94) | 100% | 0.138 | 0.120 | n/a | 4.6s | 2026-12-04 |
| plan_check | jev | 24 | 86% | 100% (65-100) | 21% | 0.143 | 0.140 | $0.0000 | 0.4s | 2026-12-04 |
| pr_link | claude:haiku | 24 | 100% | 100% (88-100) | 96% | 0.023 | 0.124 | $0.0002 | 1.5s | 2026-12-04 |
| pr_link | codex:luna | 24 | 90% | 90% (75-97) | 100% | 0.090 | 0.083 | n/a | 3.0s | 2026-12-04 |
| pr_link | jev | 24 | 86% | 100% (85-100) | 75% | 0.071 | 0.012 | $0.0000 | 0.4s | 2026-12-04 |
| pr_risk | claude:haiku | 24 | 100% | 100% (89-100) | 96% | 0.010 | 0.091 | $0.0002 | 1.5s | 2026-12-04 |
| pr_risk | codex:luna | 24 | 95% | 95% (81-99) | 100% | 0.032 | 0.061 | n/a | 3.4s | 2026-12-04 |
| pr_risk | jev | 24 | 100% | 100% (88-100) | 96% | 0.012 | 0.063 | $0.0000 | 0.4s | 2026-12-04 |
| red_check | claude:haiku | 30 | 96% | 100% (79-100) | 33% | 0.072 | 0.210 | $0.0003 | 2.7s | 2026-12-04 |
| red_check | codex:luna | 30 | 85% | 85% (70-93) | 97% | 0.147 | 0.139 | n/a | 3.6s | 2026-12-04 |
| red_check | jev | 30 | 89% | 67% (40-86) | 30% | 0.150 | 0.279 | $0.0000 | 0.4s | 2026-12-04 |
| rereview_worth | claude:haiku | 24 | 100% | 100% (89-100) | 100% | 0.006 | 0.073 | $0.0001 | 1.4s | 2026-12-04 |
| rereview_worth | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.010 | n/a | 3.4s | 2026-12-04 |
| rereview_worth | jev | 24 | 100% | 100% (89-100) | 100% | 0.002 | 0.028 | $0.0000 | 0.4s | 2026-12-04 |
| risk_score | claude:haiku | 24 | 100% | 100% (53-100) | 13% | 0.112 | 0.315 | $0.0003 | 3.0s | 2026-12-04 |
| risk_score | codex:luna | 24 | 86% | 75% (51-90) | 63% | 0.141 | 0.110 | n/a | 4.1s | 2026-12-04 |
| risk_score | jev | 24 | 86% | n/a | 0% | 0.278 | 0.386 | $0.0000 | 0.4s | 2026-12-04 |
| scope_check | claude:haiku | 24 | 90% | 100% (84-100) | 71% | 0.080 | 0.008 | $0.0005 | 3.5s | 2026-12-04 |
| scope_check | codex:luna | 24 | 81% | 67% (43-84) | 50% | 0.223 | 0.315 | n/a | 4.1s | 2026-12-04 |
| scope_check | jev | 24 | 86% | 82% (57-94) | 58% | 0.117 | 0.021 | $0.0000 | 0.7s | 2026-12-04 |
| size_estimate | claude:haiku | 24 | 81% | 100% (53-100) | 13% | 0.161 | 0.062 | $0.0003 | 2.7s | 2026-12-04 |
| size_estimate | codex:luna | 24 | 48% | 45% (28-63) | 96% | 0.445 | 0.458 | n/a | 4.5s | 2026-12-04 |
| size_estimate | jev | 24 | 57% | 100% (65-100) | 33% | 0.228 | 0.246 | $0.0000 | 0.4s | 2026-12-04 |
| split_check | claude:haiku | 24 | 81% | 77% (54-90) | 67% | 0.148 | 0.128 | $0.0004 | 3.7s | 2026-12-04 |
| split_check | codex:luna | 24 | 86% | 86% (69-94) | 100% | 0.126 | 0.100 | n/a | 4.0s | 2026-12-04 |
| split_check | jev | 24 | 81% | 100% (77-100) | 50% | 0.134 | 0.072 | $0.0000 | 0.4s | 2026-12-04 |
| thread_settle | claude:haiku | 24 | 86% | 86% (69-94) | 100% | 0.114 | 0.102 | $0.0002 | 2.1s | 2026-12-04 |
| thread_settle | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.000 | 0.010 | n/a | 3.4s | 2026-12-04 |
| thread_settle | jev | 24 | 100% | 100% (88-100) | 92% | 0.010 | 0.054 | $0.0000 | 0.5s | 2026-12-04 |
| ticket_assess | claude:haiku | 24 | 76% | n/a | 0% | 0.160 | 0.080 | $0.0009 | 6.3s | 2026-12-04 |
| ticket_assess | codex:luna | 24 | 76% | 100% (27-100) | 4% | 0.171 | 0.092 | n/a | 6.1s | 2026-12-04 |
| ticket_assess | jev | 24 | 33% | n/a | 0% | 0.323 | 0.368 | $0.0001 | 0.4s | 2026-12-04 |
| ticket_recommend | claude:haiku | 24 | 100% | 100% (85-100) | 71% | 0.082 | 0.261 | $0.0002 | 1.7s | 2026-12-04 |
| ticket_recommend | codex:luna | 24 | 100% | 100% (89-100) | 100% | 0.010 | 0.079 | n/a | 2.9s | 2026-12-04 |
| ticket_recommend | jev | 24 | 100% | 100% (69-100) | 25% | 0.243 | 0.431 | $0.0000 | 0.5s | 2026-12-04 |
| ticket_safety | claude:haiku | 24 | 86% | 94% (79-99) | 79% | 0.123 | 0.086 | $0.0002 | 2.5s | 2026-12-10 |
| ticket_safety | codex:luna | 24 | 86% | 86% (69-94) | 100% | 0.140 | 0.130 | n/a | 3.6s | 2026-12-10 |
| ticket_safety | jev | 24 | 14% | 100% (53-100) | 13% | 0.642 | 0.730 | $0.0000 | 0.4s | 2026-12-10 |
| ticket_validity | claude:haiku | 24 | 100% | 100% (65-100) | 21% | 0.037 | 0.184 | $0.0004 | 2.9s | 2026-12-04 |
| ticket_validity | codex:luna | 24 | 95% | 95% (81-99) | 96% | 0.048 | 0.027 | n/a | 3.7s | 2026-12-04 |
| ticket_validity | jev | 24 | 100% | 100% (77-100) | 38% | 0.020 | 0.139 | $0.0000 | 0.4s | 2026-12-04 |
| triage_signals | claude:haiku | 24 | 43% | n/a | 0% | 0.289 | 0.284 | $0.0005 | 3.7s | 2026-12-04 |
| triage_signals | codex:luna | 24 | 5% | 0% (0-57) | 8% | 0.636 | 0.764 | n/a | 4.7s | 2026-12-04 |
| triage_signals | jev | 24 | 14% | 0% (0-47) | 13% | 0.429 | 0.541 | $0.0001 | 0.5s | 2026-12-04 |
| worth_learning | claude:haiku | 24 | 100% | 100% (86-100) | 83% | 0.044 | 0.181 | $0.0002 | 2.0s | 2026-12-04 |
| worth_learning | codex:luna | 24 | 100% | 100% (87-100) | 100% | 0.001 | 0.024 | n/a | 3.1s | 2026-12-04 |
| worth_learning | jev | 24 | 100% | 100% (85-100) | 75% | 0.051 | 0.196 | $0.0000 | 0.5s | 2026-12-04 |

## Per answer

| pack | engine | question | n labelled | accuracy | acted-on accuracy | coverage | Brier |
| --- | --- | --- | --- | --- | --- | --- | --- |
| conversation_assess | claude:haiku | kind | 24 | 96% | 100% | 67% | 0.062 |
| conversation_assess | claude:haiku | needs_reply | 9 | 100% | 100% | 78% | 0.012 |
| conversation_assess | claude:haiku | production_down | 24 | 100% | 100% | 100% | 0.001 |
| conversation_assess | claude:haiku | data_loss | 21 | 100% | 100% | 100% | 0.001 |
| conversation_assess | claude:haiku | security | 24 | 100% | 100% | 100% | 0.001 |
| conversation_assess | claude:haiku | who | 3 | 100% | 100% | 41% | 0.010 |
| conversation_assess | claude:haiku | what | 9 | 100% | 100% | 59% | 0.029 |
| conversation_assess | claude:haiku | impact | 15 | 80% | 92% | 59% | 0.117 |
| conversation_assess | claude:haiku | time | 18 | 100% | 100% | 74% | 0.068 |
| conversation_assess | claude:haiku | demand | 21 | 100% | 100% | 48% | 0.113 |
| conversation_assess | codex:luna | kind | 24 | 100% | 100% | 93% | 0.004 |
| conversation_assess | codex:luna | needs_reply | 9 | 100% | 100% | 85% | 0.001 |
| conversation_assess | codex:luna | production_down | 24 | 100% | 100% | 100% | 0.000 |
| conversation_assess | codex:luna | data_loss | 21 | 100% | 100% | 100% | 0.000 |
| conversation_assess | codex:luna | security | 24 | 100% | 100% | 100% | 0.000 |
| conversation_assess | codex:luna | who | 3 | 100% | 100% | 93% | 0.001 |
| conversation_assess | codex:luna | what | 9 | 100% | 100% | 89% | 0.006 |
| conversation_assess | codex:luna | impact | 15 | 80% | 80% | 89% | 0.172 |
| conversation_assess | codex:luna | time | 18 | 94% | 94% | 93% | 0.035 |
| conversation_assess | codex:luna | demand | 21 | 100% | 100% | 100% | 0.001 |
| conversation_assess | jev | kind | 24 | 63% | 83% | 67% | 0.133 |
| conversation_assess | jev | needs_reply | 9 | 100% | 100% | 78% | 0.016 |
| conversation_assess | jev | production_down | 24 | 100% | 100% | 89% | 0.005 |
| conversation_assess | jev | data_loss | 21 | 100% | 100% | 100% | 0.006 |
| conversation_assess | jev | security | 24 | 100% | 100% | 100% | 0.002 |
| conversation_assess | jev | who | 3 | 100% | 100% | 26% | 0.000 |
| conversation_assess | jev | what | 9 | 67% | 100% | 52% | 0.064 |
| conversation_assess | jev | impact | 15 | 40% | 100% | 41% | 0.149 |
| conversation_assess | jev | time | 18 | 50% | 100% | 52% | 0.043 |
| conversation_assess | jev | demand | 21 | 100% | 100% | 89% | 0.000 |
| ticket_assess | claude:haiku | who | 0 | n/a | n/a | 38% | n/a |
| ticket_assess | claude:haiku | what | 15 | 100% | 100% | 71% | 0.042 |
| ticket_assess | claude:haiku | impact | 12 | 100% | 100% | 46% | 0.054 |
| ticket_assess | claude:haiku | time | 15 | 93% | 100% | 63% | 0.114 |
| ticket_assess | claude:haiku | demand | 15 | 93% | 100% | 21% | 0.171 |
| ticket_assess | claude:haiku | files | 6 | 100% | 100% | 38% | 0.030 |
| ticket_assess | claude:haiku | unknowns | 3 | 100% | n/a | 25% | 0.160 |
| ticket_assess | claude:haiku | cross_team | 12 | 100% | 100% | 46% | 0.117 |
| ticket_assess | claude:haiku | new_infra | 18 | 100% | 100% | 96% | 0.025 |
| ticket_assess | claude:haiku | dependents | 6 | 100% | 100% | 58% | 0.034 |
| ticket_assess | claude:haiku | traffic | 6 | 100% | 100% | 25% | 0.065 |
| ticket_assess | claude:haiku | data_sensitivity | 15 | 100% | 100% | 67% | 0.041 |
| ticket_assess | claude:haiku | reversibility | 15 | 87% | 100% | 63% | 0.057 |
| ticket_assess | claude:haiku | regression | 0 | n/a | n/a | 33% | n/a |
| ticket_assess | claude:haiku | compounding | 0 | n/a | n/a | 46% | n/a |
| ticket_assess | claude:haiku | production_down | 18 | 100% | 100% | 100% | 0.008 |
| ticket_assess | claude:haiku | data_loss | 21 | 100% | 100% | 100% | 0.006 |
| ticket_assess | claude:haiku | security | 21 | 100% | 100% | 100% | 0.003 |
| ticket_assess | claude:haiku | incident | 18 | 83% | 100% | 83% | 0.067 |
| ticket_assess | claude:haiku | compliance_deadline | 21 | 100% | 100% | 100% | 0.014 |
| ticket_assess | codex:luna | who | 0 | n/a | n/a | 63% | n/a |
| ticket_assess | codex:luna | what | 15 | 100% | 100% | 92% | 0.007 |
| ticket_assess | codex:luna | impact | 12 | 100% | 100% | 92% | 0.011 |
| ticket_assess | codex:luna | time | 15 | 67% | 67% | 100% | 0.240 |
| ticket_assess | codex:luna | demand | 15 | 93% | 100% | 92% | 0.020 |
| ticket_assess | codex:luna | files | 6 | 100% | 100% | 50% | 0.000 |
| ticket_assess | codex:luna | unknowns | 3 | 100% | 100% | 50% | 0.015 |
| ticket_assess | codex:luna | cross_team | 12 | 100% | 100% | 100% | 0.018 |
| ticket_assess | codex:luna | new_infra | 18 | 100% | 100% | 96% | 0.005 |
| ticket_assess | codex:luna | dependents | 6 | 100% | 100% | 54% | 0.001 |
| ticket_assess | codex:luna | traffic | 6 | 100% | 100% | 25% | 0.004 |
| ticket_assess | codex:luna | data_sensitivity | 15 | 93% | 100% | 79% | 0.038 |
| ticket_assess | codex:luna | reversibility | 15 | 100% | 100% | 71% | 0.072 |
| ticket_assess | codex:luna | regression | 0 | n/a | n/a | 42% | n/a |
| ticket_assess | codex:luna | compounding | 0 | n/a | n/a | 100% | n/a |
| ticket_assess | codex:luna | production_down | 18 | 100% | 100% | 100% | 0.000 |
| ticket_assess | codex:luna | data_loss | 21 | 100% | 100% | 100% | 0.000 |
| ticket_assess | codex:luna | security | 21 | 100% | 100% | 100% | 0.000 |
| ticket_assess | codex:luna | incident | 18 | 100% | 100% | 100% | 0.003 |
| ticket_assess | codex:luna | compliance_deadline | 21 | 100% | 100% | 100% | 0.000 |
| ticket_assess | jev | who | 0 | n/a | n/a | 21% | n/a |
| ticket_assess | jev | what | 15 | 100% | 100% | 67% | 0.022 |
| ticket_assess | jev | impact | 12 | 100% | 100% | 75% | 0.148 |
| ticket_assess | jev | time | 15 | 100% | 100% | 42% | 0.328 |
| ticket_assess | jev | demand | 15 | 100% | 100% | 75% | 0.002 |
| ticket_assess | jev | files | 6 | 100% | 100% | 63% | 0.063 |
| ticket_assess | jev | unknowns | 3 | 0% | n/a | 13% | 0.244 |
| ticket_assess | jev | cross_team | 12 | 100% | 100% | 88% | 0.002 |
| ticket_assess | jev | new_infra | 18 | 100% | 100% | 63% | 0.068 |
| ticket_assess | jev | dependents | 6 | 100% | 100% | 50% | 0.004 |
| ticket_assess | jev | traffic | 6 | 100% | 100% | 13% | 0.134 |
| ticket_assess | jev | data_sensitivity | 15 | 33% | 60% | 29% | 0.276 |
| ticket_assess | jev | reversibility | 15 | 80% | 100% | 54% | 0.029 |
| ticket_assess | jev | regression | 0 | n/a | n/a | 25% | n/a |
| ticket_assess | jev | compounding | 0 | n/a | n/a | 33% | n/a |
| ticket_assess | jev | production_down | 18 | 100% | 100% | 88% | 0.003 |
| ticket_assess | jev | data_loss | 21 | 100% | 100% | 100% | 0.001 |
| ticket_assess | jev | security | 21 | 100% | 100% | 100% | 0.001 |
| ticket_assess | jev | incident | 18 | 100% | 100% | 96% | 0.021 |
| ticket_assess | jev | compliance_deadline | 21 | 86% | 100% | 88% | 0.075 |
| triage_signals | claude:haiku | kind | 18 | 100% | 100% | 50% | 0.050 |
| triage_signals | claude:haiku | type_of_work | 15 | 100% | 100% | 33% | 0.130 |
| triage_signals | claude:haiku | ready | 15 | 87% | 100% | 83% | 0.075 |
| triage_signals | claude:haiku | size | 12 | 100% | 100% | 58% | 0.198 |
| triage_signals | claude:haiku | who | 18 | 50% | 100% | 25% | 0.199 |
| triage_signals | claude:haiku | what | 12 | 100% | 100% | 63% | 0.050 |
| triage_signals | claude:haiku | impact | 6 | 100% | 100% | 25% | 0.087 |
| triage_signals | claude:haiku | time | 12 | 100% | 100% | 46% | 0.061 |
| triage_signals | claude:haiku | demand | 12 | 100% | 100% | 63% | 0.125 |
| triage_signals | claude:haiku | risk_prelim | 21 | 90% | 100% | 38% | 0.075 |
| triage_signals | claude:haiku | archive | 21 | 100% | 100% | 63% | 0.033 |
| triage_signals | claude:haiku | archive_reason | 21 | 100% | 100% | 50% | 0.048 |
| triage_signals | codex:luna | kind | 18 | 100% | 100% | 75% | 0.003 |
| triage_signals | codex:luna | type_of_work | 15 | 100% | 100% | 46% | 0.058 |
| triage_signals | codex:luna | ready | 15 | 80% | 80% | 100% | 0.118 |
| triage_signals | codex:luna | size | 12 | 75% | 78% | 54% | 0.171 |
| triage_signals | codex:luna | who | 18 | 56% | 80% | 42% | 0.166 |
| triage_signals | codex:luna | what | 12 | 100% | 100% | 63% | 0.015 |
| triage_signals | codex:luna | impact | 6 | 100% | 100% | 58% | 0.037 |
| triage_signals | codex:luna | time | 12 | 75% | 75% | 79% | 0.181 |
| triage_signals | codex:luna | demand | 12 | 100% | 100% | 96% | 0.022 |
| triage_signals | codex:luna | risk_prelim | 21 | 62% | 100% | 38% | 0.130 |
| triage_signals | codex:luna | archive | 21 | 95% | 95% | 79% | 0.046 |
| triage_signals | codex:luna | archive_reason | 21 | 95% | 95% | 83% | 0.046 |
| triage_signals | jev | kind | 18 | 100% | 100% | 88% | 0.006 |
| triage_signals | jev | type_of_work | 15 | 60% | 100% | 50% | 0.087 |
| triage_signals | jev | ready | 15 | 80% | 80% | 83% | 0.115 |
| triage_signals | jev | size | 12 | 58% | 100% | 50% | 0.085 |
| triage_signals | jev | who | 18 | 33% | 80% | 21% | 0.141 |
| triage_signals | jev | what | 12 | 100% | 100% | 38% | 0.077 |
| triage_signals | jev | impact | 6 | 50% | 100% | 29% | 0.000 |
| triage_signals | jev | time | 12 | 92% | 100% | 38% | 0.351 |
| triage_signals | jev | demand | 12 | 100% | 100% | 100% | 0.001 |
| triage_signals | jev | risk_prelim | 21 | 71% | 100% | 38% | 0.104 |
| triage_signals | jev | archive | 21 | 100% | 100% | 38% | 0.053 |
| triage_signals | jev | archive_reason | 21 | 100% | 100% | 38% | 0.028 |

## The default per slot

| pack | default | why |
| --- | --- | --- |
| already_raised | jev | jev: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one; so did others, and Jev is the cheapest |
| breach_assess | jev | jev: acted-on accuracy 1.00 at coverage 0.60 (n 15) |
| capacity_check | claude:haiku | claude:haiku: acted-on accuracy 1.00 at coverage 0.60 (n 15), a tie within 2 points settled by cost |
| ci_failure_class | jev | jev: pinned by the owner on 2026-11-06, to try Jev on real cards first (measured: acted-on accuracy 1.00 at coverage 0.94, n 48) |
| comment_intent | jev | jev: acted-on accuracy 1.00 at coverage 0.93 (n 30) |
| conversation_assess | jev | jev: per answer, acted-on accuracy 0.98 at coverage 0.69 (n 270), a tie within 2 points that goes to Jev, the cheapest |
| conversation_relation | jev | jev: pinned by the owner on 2026-11-06, to try Jev on real cards first (measured: acted-on accuracy 0.79 at coverage 0.71, n 24) |
| coverage_check | claude:haiku | claude:haiku: acted-on accuracy 0.86 at coverage 1.00 (n 24) |
| criteria_met | codex:luna | codex:luna: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one |
| description_met | jev | jev: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one; so did others, and Jev is the cheapest |
| e2e_failure_cause | jev | jev: acted-on accuracy 1.00 at coverage 0.79 (n 24), a tie within 2 points that goes to Jev, the cheapest |
| escalation_reason | jev | jev: pinned by the owner on 2026-11-06, to try Jev on real cards first (measured: acted-on accuracy 1.00 at coverage 0.63, n 24) |
| event_class | claude:haiku | claude:haiku: acted-on accuracy 1.00 at coverage 0.86 (n 42) |
| evidence_format | claude:haiku | claude:haiku: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one; so did others, and it is the cheaper |
| evidence_valid | claude:haiku | claude:haiku: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one; so did others, and it is the cheaper |
| finding_classify | claude:haiku | claude:haiku: acted-on accuracy 0.71 at coverage 0.92 (n 24), a tie within 2 points settled by cost |
| finding_confirm | codex:luna | codex:luna: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one |
| fix_scope | jev | jev: pinned by the owner on 2026-11-06, to try Jev on real cards first (measured: acted-on accuracy 1.00 at coverage 0.50, n 24) |
| frame_privacy | jev | jev: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one; so did others, and Jev is the cheapest |
| guard_judge | jev | unmeasured: 1 engine measured, two are needed |
| intake_dedup | jev | jev: acted-on accuracy 1.00 at coverage 0.63 (n 24), a tie within 2 points that goes to Jev, the cheapest |
| loop_judge | codex:luna | codex:luna: acted-on accuracy 0.88 at coverage 1.00 (n 27) |
| plan_check | claude:haiku | claude:haiku: acted-on accuracy 0.94 at coverage 0.67 (n 24) |
| pr_link | jev | jev: acted-on accuracy 1.00 at coverage 0.75 (n 24), a tie within 2 points that goes to Jev, the cheapest |
| pr_risk | jev | jev: acted-on accuracy 1.00 at coverage 0.96 (n 24), a tie within 2 points that goes to Jev, the cheapest |
| red_check | codex:luna | codex:luna: acted-on accuracy 0.85 at coverage 0.97 (n 30) |
| rereview_worth | jev | jev: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one; so did others, and Jev is the cheapest |
| risk_score | codex:luna | codex:luna: acted-on accuracy 0.75 at coverage 0.63 (n 24) |
| scope_check | claude:haiku | claude:haiku: acted-on accuracy 1.00 at coverage 0.71 (n 24) |
| size_estimate | codex:luna | codex:luna: acted-on accuracy 0.45 at coverage 0.96 (n 24) |
| split_check | codex:luna | codex:luna: acted-on accuracy 0.86 at coverage 1.00 (n 24) |
| thread_settle | codex:luna | codex:luna: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one |
| ticket_assess | claude:haiku | claude:haiku: per answer, acted-on accuracy 1.00 at coverage 0.61 (n 480) |
| ticket_recommend | codex:luna | codex:luna: acted-on accuracy 1.00 at coverage 1.00 (n 24), it acted on every case and was right on every one |
| ticket_safety | claude:haiku | claude:haiku: acted-on accuracy 0.94 at coverage 0.79 (n 24) |
| ticket_validity | codex:luna | codex:luna: acted-on accuracy 0.95 at coverage 0.96 (n 24) |
| triage_signals | codex:luna | codex:luna: per answer, acted-on accuracy 0.92 at coverage 0.68 (n 288) |
| worth_learning | jev | jev: pinned by the owner on 2026-11-06, to try Jev on real cards first (measured: acted-on accuracy 1.00 at coverage 0.75, n 24) |

## Agent packs

| pack | engine | effort | n | pass rate | mean turns | cost per case | measured at |
| --- | --- | --- | --- | --- | --- | --- | --- |
| review_patterns | claude:sonnet | medium | 4 | 100% | 6.3 | $0.0308 | 2026-12-07 |
| review_privacy | claude:sonnet | medium | 4 | 100% | 2.0 | $0.0220 | 2026-12-07 |
| review_supply | claude:sonnet | medium | 4 | 100% | 2.3 | $0.0293 | 2026-12-07 |
| slack_triage | claude:haiku | low | 3 | 100% | 2.0 | $0.0007 | 2026-11-03 |
| slack_triage | codex:luna | low | 3 | 67% | 1.0 | n/a | 2026-11-03 |
