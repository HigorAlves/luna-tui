# App

The app target's own code: entry point, composition, feature flags (Labs), the SwiftData store (Store/, Records/), updates (Sparkle, direct build only), menu, Dock, icons, sounds, keys and the Settings sections that belong to the app itself (iCloud, updates, app icon, Labs).

## Files

### top level
- `AppDelegate.swift` — launch: starts and wires what it names once in its private `Collaborators` (each `= .shared`), never `Type.shared` in a body
- `AppIconChoice.swift`
- `AppIcons.swift` — the running app's icon
- `AppLinks.swift` — the website's address
- `Composition.swift` — the one place things are set up at launch: the theme provider, Markdown hooks, the buddy's hooks; the long-lived objects (still their singletons for now); `.lunaEnvironment()`, which puts every `@Observable` store in the SwiftUI environment and every root applies (`LunaEnvironmentTests`), and the actions of services that are not observable as environment values (`\.playSound`, `\.scanUsage`, `\.assistantHasEngine`, `\.vercelConfigurationChanged`, `\.keychainRead`, `\.openOnboarding`; defined beside their owner, handed in here); the ratchet on `Type.shared` (`SingletonRatchetTests`, allowances in `LunaTests/Support/Singletons/`) keeps the count from growing
- `DockPresence.swift` — in the Dock while a window is open
- `FeatureFlags.swift` — this Mac's overrides, Labs unlocked, the engines told of a change
- `KeychainStoreShared.swift`
- `LocalKeys.swift`
- `LunaApp.swift`
- `MainMenu.swift`
- `Notifications.swift`
- `Preference.swift`
- `SoundEngine.swift`
- `TimeFormatting.swift`
- `UpdateMenu.swift`

### Settings/
- `AppIconPicker.swift` — Settings → General's app icon
- `ICloudSection.swift`
- `LabsPane.swift` — Settings → Labs, the flags: shown once ten taps on About's logo unlocked it
- `UpdatesSection.swift` — Settings → General → Updates, direct build

### Store/
- `CloudSync.swift` — iCloud or local, and why
- `DeviceIdentity.swift`
- `LegacyImport.swift` — the old JSON files into the store, once
- `LunaStore.swift` — the one SwiftData container

### Store/Records/
- `AgentSessionRecord.swift`
- `BoardStateRecord.swift`
- `BoardTaskRecord.swift`
- `DeskRecord.swift`
- `DeskWindowRecord.swift`
- `FocusSessionRecord.swift`
- `LunaSchema.swift` — versioned schema + migration plan; V3 adds the desks, V4 the board
- `WritingActivityRecord.swift`
- `WritingPatternRecord.swift`

### Updates/
- `AppVersion.swift` — the running version, build and update channel; UpdaterMode, both builds
- `Updater.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Records/             LunaSchema (versioned schema + migration plan; V3 adds the desks, V4 the board) and the SwiftData models, one per
                                file (FocusSessionRecord, WritingPatternRecord, WritingActivityRecord, DeskRecord + DeskWindowRecord,
                                BoardTaskRecord + BoardStateRecord: the retired board's records, kept as they were, read only by LegacyBoardExport)
```

```
    Models/FeatureFlags         FeatureFlag (work shipped switched off: onboarding, sessionTools, integrations.teams, integrations.vercel, billing.api; each one's default,
                                group, what it requires), FeatureFlags (this Mac's overrides, Labs unlocked, the engines told of
                                a change), LabsUnlock (ten taps on About's logo)
```

```
    Services/                   HookServer + ModBridge (the mod's socket), JSONSpans (cuts entries out of a JSON text, every other byte kept),
                                ClaudePluginInstaller, CodexHookInstaller (Settings → Mod's Codex in a terminal: the bridge copied, hooks.json as
                                shown), ClaudeService, SoundEngine, WindowContextCapture (+ PromptTarget: the window a chat's
                                context names, by its app and frame),
                                IslandHotkey (the island's shortcut, a Carbon hotkey: no permission needed), BoardHotkey (⌘⇧B: Luna's window from any app),
                                AppIcons (the running app's icon), DockPresence (in the Dock while a window is open), MainMenu
```

```
    Services/Updates/           Updater: Sparkle 2, the direct build only (`#if !APPSTORE`), the only file that imports it
```

```
    Services/Store/             LunaStore (the one SwiftData container), CloudSync (iCloud or local, and why), DeviceIdentity,
                                LegacyImport (the old JSON files into the store, once)
```
