# Features/Integrations/Teams

Microsoft Teams: device code auth, Graph client, items, inbox, Settings.

## Files

### API/
- `TeamsClient.swift` — Graph v1.0: the bearer, @odata.nextLink, a 401 renewed once, a 429 waited out as Teams asks, a 404 as TeamsNotFound; TeamsText: HTML ↔ plain; injectable transport

### Live/
- `TeamsAuth.swift` — Microsoft's device code flow and renewal, by hand: no MSAL, no secret
- `TeamsInbox+Actions.swift`
- `TeamsInbox+Loop.swift`
- `TeamsInbox+Read.swift`
- `TeamsInbox+SignIn.swift`
- `TeamsInbox.swift` — the sign-in, the one loop once signed in, sleep and wake heard, one read, items filled by id, what you do; TeamsSay: the buddy's lines, held; TeamsLog: what Luna's log may say, never text, names or emails
- `TeamsLog.swift`
- `TeamsSay.swift`

### Logic/
- `TeamsItem.swift` — an item in memory: a chat, or a channel post and its replies; TeamsItemRecord, what is kept: ids, times, your state, never text or names; TeamsCursors, TeamsInboxState, TeamsFlag, TeamsFilter, TeamsTicketDraft
- `TeamsItems.swift` — the rules, pure: fold, touch, split, order, clocks, Teams' flags then your rules, quiet hours and presence, notices, Make a ticket; TeamsWords, TeamsPresence
- `TeamsSettings.swift` — Settings → Chat → Microsoft Teams, per Mac in defaults: On, the Client ID and tenant, the account, the scopes granted and asked, Read every, Watch, Muted, Teams' flags, Shared with Slack | Teams only, quiet with presence, Sort the rest, Mark read; TeamsPermission, the study's "What Luna may do"; the two tokens' Keychain item names; `lunaClientId`, Luna's own registration once it exists

### Settings/
- `TeamsSettingsPane.swift` — Settings → Chat → Microsoft Teams, `TeamsSettings.dc.html` in one column; the Client ID and "How to register Luna in Azure" until Luna has its own

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Teams/               TeamsSettings (Settings → Chat → Microsoft Teams, per Mac in defaults: On, the Client ID and tenant, the
                                account, the scopes granted and asked, Read every, Watch, Muted, Teams' flags, Shared with Slack | Teams only,
                                quiet with presence, Sort the rest, Mark read; TeamsPermission, the study's "What Luna may do"; the two
                                tokens' Keychain item names; `lunaClientId`, Luna's own registration once it exists), TeamsItem (an item in
                                memory: a chat, or a channel post and its replies; TeamsItemRecord, what is kept: ids, times, your state, never
                                text or names; TeamsCursors, TeamsInboxState, TeamsFlag, TeamsFilter, TeamsTicketDraft)
```

```
    Services/Integrations/Teams/ TeamsAuth (Microsoft's device code flow and renewal, by hand: no MSAL, no secret), TeamsClient (Graph
                                v1.0: the bearer, @odata.nextLink, a 401 renewed once, a 429 waited out as Teams asks, a 404 as TeamsNotFound; TeamsText: HTML ↔ plain;
                                injectable transport), TeamsItems (the rules, pure: fold, touch, split, order, clocks, Teams' flags then your
                                rules, quiet hours and presence, notices, Make a ticket; TeamsWords, TeamsPresence), TeamsInbox (the sign-in,
                                the one loop once signed in, sleep and wake heard, one read, items filled by id, what you do; TeamsSay: the
                                buddy's lines, held; TeamsLog: what Luna's log may say, never text, names or emails)
```
