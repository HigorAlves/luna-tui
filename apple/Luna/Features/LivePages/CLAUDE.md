# Features/LivePages

An agent's page_show pages: rules, store and sandboxed windows.

## Files

### Logic/
- `LivePages.swift` — an agent's `page_show`, pure: options read and refused, where pages are kept, the content rules, the document's policy, the one navigation, a pick from the button only

### Live/
- `LivePageStore.swift` — LivePageStore: written, read back, picked, removed with their session

### Window/
- `LivePageCard.swift` — + LivePageCards
- `LivePageWindow.swift` — + LivePageWindows, LiveWebView: a Live page's options, each in its sandboxed WKWebView, and Luna's Pick
