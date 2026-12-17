# Features/Harness

Recipes (luna-harness.json), prompts, engine choices and readiness, Start's decision, keys and spend, and the Harness Settings panes and sheets.

## Files

### Live/
- `HarnessCatalog.swift` — built-ins, installed plugins' recipes and versions, the user's, the refused and why
- `HarnessCredentials.swift` — AgentBilling; how a · API key reaches its own CLI and every other run is kept off keys: the child's environment, Codex's provider flags, a spare's fingerprint
- `HarnessKeyCheck.swift` — the Add key sheet's Test: one GET /v1/models, injectable transport
- `HarnessSetup.swift` — this Mac's Harness settings, the keys' facts and spend; saves and removes the shared key

### Logic/
- `AppleTicketSize.swift` — pure: whether a ticket looks big for Apple and why; AppleStartGate, Bigger tickets' three answers; HarnessStartGate.apple, the gate Start asks; AppleStartQuestion, the sheet's view of the question held
- `HarnessChoices.swift` — pure: readiness from HarnessFacts, the menu's rows, default, fallback, spend, which choice a ticket runs on
- `HarnessEngine.swift` — claude, codex, apple: the cards
- `HarnessRecipe.swift` — luna-harness.json, schema 1
- `HarnessSettings.swift` — Settings → Sessions → Start on this Mac's Defaults and each recipe's engine, per Mac in defaults
- `HarnessStart.swift` — pure: Start's decision, the fallback and the ticket's words; HarnessStartGate, the question at Start; HarnessSpendMeter, a turn's cost
- `RecipeEditing.swift` — the recipe sheet's decisions, pure: the plugin list and its state, Insert, the placeholders in place and the nearest fix, phases, Edit a copy, Save

### Settings/
- `HarnessEngineMenu.swift` — the engine chip and its five rows, HarnessMark, the Lighter model pill: the board's menus reuse them
- `HarnessKeySheet.swift` — Add key / Edit
- `HarnessLearnMore.swift` — "What each is good at": HarnessStrengths, the table, its Learn more link
- `HarnessRecipeSheet.swift` — New recipe / Edit recipe, `HarnessRecipe.dc.html` on TaskSheetParts: Runs on, Needs a plugin, Used for, the prompt with its placeholders in place (RecipeTemplateEditor) and a preview, reply, phases, Done when; a plugin's or a built-in recipe read only, Edit a copy
- `HarnessesPane.swift` — Settings → AI Tools → Sessions → Start on this Mac, `HarnessSettings.dc.html` in one column: Defaults, Recipes; its engines are Agents'
- `RecipeTemplateEditor.swift`

### Window/
- `AppleStartSheet.swift` — the gate's question at Start on a big ticket for Apple
- `EngineMenus.swift` — RunEngineLabel, the composer's engine rows

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Harness/             the five engine choices: HarnessEngine (claude, codex, apple: the cards), HarnessChoice (Claude Code,
                                Claude Code · API, Codex, Codex · API, Apple Intelligence: engine, payment, name as menus show it; old agent
                                values read leniently), HarnessReadiness; HarnessSettings (Settings → Sessions → Start on this Mac's Defaults and each recipe's
                                engine, per Mac in defaults), HarnessKeyFacts (a key's last four, never the key), HarnessSpend (each key's
                                month and the 80/90/100 % lines said); HarnessChoices (pure: readiness from HarnessFacts, the menu's rows,
                                default, fallback, spend, which choice a ticket runs on); HarnessStart (pure: Start's decision, the
                                fallback and the ticket's words; HarnessStartGate, the question at Start; HarnessSpendMeter, a turn's cost)
```

```
    Views/Settings/             SettingsView, BuddySettingsPane (Settings → Buddy), IslandPane (Settings → Island),
                                LabsPane (Settings → Labs, the flags: shown once ten taps on About's logo unlocked it),
                                AppIconPicker (Settings → General's app icon), SessionsSettingsPane (Settings → AI Tools → Sessions: chat text, what a new session starts with, warm spares, rows kept, how long Previous keeps a closed session, Close empty sessions, Clear history, renames written to Claude Code, the terminal; its values are `SessionsSettings`, one `agents.…` key each, read where they apply, every read safe), AssistantPane (Settings → Assistant),
                                AppTokens (apps picked by bundle ID: rules, hide while focusing), FocusDeskSection (Settings → Focus's desk),
                                FocusRulesSection (Settings → Focus's quiet focus and what it lets through),
                                UpdatesSection (Settings → General → Updates, direct build), BoardSettingsPane (Settings → Harness → Tickets & Planner: the rituals, your day with its time zone, rollover, the timebox, features, bound to the machine) +
                                BoardClocksSection (its Clocks: the machine's SLA gate and cycle) + BoardLabelsSection (colour, rename, delete), AgentsPane (Settings → AI Tools → Agents: Claude Code, Codex and Apple Intelligence, each with its sign-in
                                and, for Claude and Codex, its API key and what it may spend a month; the keys are the Assistant's too),
                                HarnessesPane (Settings → AI Tools → Sessions → Start on this Mac, `HarnessSettings.dc.html` in one column: Defaults, Recipes;
                                its engines are Agents') + HarnessRecipeSheet (New recipe / Edit
                                recipe, `HarnessRecipe.dc.html` on TaskSheetParts: Runs on, Needs a plugin, Used for, the prompt with its
                                placeholders in place (RecipeTemplateEditor) and a preview, reply, phases, Done when; a plugin's or a
                                built-in recipe read only, Edit a copy) + HarnessKeySheet (Add
                                key / Edit) + HarnessEngineMenu (the engine chip and its five rows, HarnessMark, the Lighter model pill: the board's
                                menus reuse them) + HarnessLearnMore ("What each is good at": HarnessStrengths, the table, its Learn more link) +
                                Machine/MachineCredentialsCard (the machine's credentials of one kind: Test, Replace, Remove; this Mac keeps no copy) on MachineCredentials (one desk a kind, its words) and LunaMachine's CredentialDesk (the rules),
                                ChatSettingsParts (the rows, tokens, pickers and menus the chat panes share),
                                ConfigEditSheet (another CLI's file, line by line, before the yes),
                                SchedulesSection (+ ScheduleSheet: Settings → Sessions → Schedules),
                                MachinePane (Settings → Integrations → Luna machine: whether it answers, its address, token and Test) + MachineLifecycleCard
                                (its commands and their output, direct build), TeamsSettingsPane (Settings → Chat → Microsoft Teams, `TeamsSettings.dc.html` in one column; the Client ID and
                                "How to register Luna in Azure" until Luna has its own)
```

```
    Services/Harness/           HarnessRecipe (luna-harness.json, schema 1) + HarnessPrompt (fills it from the ticket)
                                (pure: whose prompt Start sends from a stage, `HarnessPrompt.source`; Used for, `usedFor`; Start's line,
                                `startLine`), RecipeEditing (the recipe sheet's decisions, pure: the plugin list and its state, Insert, the
                                placeholders in place and the nearest fix, phases, Edit a copy, Save), HarnessCatalog
                                (built-ins, installed plugins' recipes and versions, the user's, the refused and why), HarnessSetup (this Mac's Harness
                                settings, the keys' facts and spend; saves and removes the shared key), HarnessKeyCheck (the Add key sheet's
                                Test: one GET /v1/models, injectable transport), HarnessCredentials (AgentBilling; how a · API key reaches
                                its own CLI and every other run is kept off keys: the child's environment, Codex's provider flags, a
                                spare's fingerprint), AppleTicketSize (pure: whether a ticket looks big for Apple and why; AppleStartGate,
                                Bigger tickets' three answers; HarnessStartGate.apple, the gate Start asks; AppleStartQuestion, the sheet's
                                view of the question held): docs/notch/HARNESS.md
```
