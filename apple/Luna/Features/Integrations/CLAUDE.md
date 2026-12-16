# Features/Integrations

Integration plumbing shared by all (driver, source, feed) and one subfolder per service.

Collaborators come through `init` (defaults `= .shared`), views read stores with `@Environment`; `Logic/` has no `.shared`. A default that would close a launch-time cycle is an `@autoclosure` read at use (`MachineHost.live`'s details).

## Files

### Island/
- `IntegrationDetailView.swift`

### Live/
- `IntegrationState.swift` — an integration against what Luna holds now: its Keychain item and Labs flag
- `IntegrationDriver.swift`
- `IntegrationSource.swift`

### Logic/
- `Integration.swift`
- `IntegrationFeed.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Services/Integrations/      Vercel's poller (IntegrationDriver, IntegrationSource) + GitHubActivity (the hub the Luna machine's pull requests feed: the
                                buddy's lines, Home, the Inbox, scenes, mentions and a session's git context read it)
```
