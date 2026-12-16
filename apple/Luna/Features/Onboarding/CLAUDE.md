# Features/Onboarding

The first-run window and its decisions, permission probe and hand-off panel.

## Files

### Live/
- `SettingsHandoff.swift` — the small panel beside System Settings while a permission is turned on: Luna's icon to drag in; HandoffPlacement, pure

### Logic/
- `Onboarding.swift`

### Views/
- `OnboardingSteps.swift` — Welcome, Personalize, Agents, Permissions, Done
- `OnboardingView.swift` — one centred card per step, the buddy's theme

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Onboarding           the first-run window's decisions, pure: OnboardingStep (welcome, personalize, agents, permissions, done),
                                OnboardingFlow (back, continue, skip on the first step only), OnboardingRecord (how it ended and the step it was
                                left on, per Mac in defaults; when it opens by itself), OnboardingPermission(s) (what Luna asks, "2 of 3 granted")
```

```
    Views/Onboarding/           the first-run window (`docs/design/onboarding/onboarding-page.html`): OnboardingView (one centred card per step,
                                the buddy's theme) + OnboardingSteps (Welcome, Personalize, Agents, Permissions, Done); direct build only
```

```
    Services/Onboarding/        SettingsHandoff (the small panel beside System Settings while a permission is turned on: Luna's icon to drag in;
                                HandoffPlacement, pure) + OnboardingPermissionProbe (what is granted, what Grant does)
```


## Rules that belong here

Moved from the root CLAUDE.md, which keeps a pointer.

### First run
- The first-run window (`OnboardingView`, direct build only, behind the `onboarding` Labs flag) opens by itself once, at the first launch of an install that has no settings yet (`OnboardingRecord.showsAtLaunch`: never twice, never for an existing install, never in the test host), and again only from "Set up Luna…" (menu bar, Settings → General). Closing it before the end counts as skipping.
- It asks only for what Luna uses (Accessibility, Calendar, Microphone and Speech): never Notifications, Screen Recording or Full Disk Access. Every request is the user's click on Grant…; nothing is requested at launch. Badges are read when the window comes forward, never polled.
- The hand-off panel (`SettingsHandoff`) exists only while a pane is open for it. It finds System Settings' window by owner and frame (`ListedWindow`), never its title or contents, and sits beside it (`HandoffPlacement`).
- Its agents step reuses what Settings → Agents shows (`AssistantSignIn`, `ClaudePluginManager`); the mod's install is the Mod pane's own path.
