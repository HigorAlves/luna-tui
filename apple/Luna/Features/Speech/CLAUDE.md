# Features/Speech

Dictation and read aloud: SpeechSession, SpeakController, FillerCleaner, metrics, ReadAloud, and the notch's speak and coach views.

## Files

### Island/
- `SpeakIslandView.swift`
- `VoiceWave.swift`

### Live/
- `ComposerVoice.swift` — Services/Speech: the composer's dictation
- `ReadAloud.swift` — a session's reply on the Mac's voices
- `SpeakController.swift` — dictate, practice; `isBusy` (Ask Luna's take has the mic) is set by `AskController.live`, so it holds no reference to it
- `SpeechSession.swift` — mic → SpeechAnalyzer, while the key is held
- `VoiceLevel.swift`

### Logic/
- `FillerCleaner.swift`
- `Speakable.swift` — a reply as words to say
- `SpeechMetrics.swift` — + ReadAloudCheck, TidyGuard

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Services/Speech/            SpeechSession (mic → SpeechAnalyzer, while the key is held), SpeakController (dictate, practice),
                                FillerCleaner, SpeechMetrics (+ ReadAloudCheck, TidyGuard), ReadAloud (a session's reply on the Mac's voices)
```
