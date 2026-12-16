import FoundationModels
import BuddyEngine

/// What Apple's model answers with: the reply, and how the buddy feels
/// saying it, so the emote is chosen with the words.
@Generable
struct BuddyReply {
    @Guide(description: "The reply to the user, in plain text.")
    var text: String

    @Guide(description: "How you feel saying it.")
    var mood: Mood

    /// The shared emotes a reply can come with: every buddy has them.
    @Generable
    enum Mood: String, CaseIterable, Sendable {
        case happy, laugh, love, surprised, confused, sad, proud, wink

        var emote: BotEmote {
            switch self {
            case .happy:     .happy
            case .laugh:     .laugh
            case .love:      .love
            case .surprised: .surprised
            case .confused:  .confused
            case .sad:       .sad
            case .proud:     .proud
            case .wink:      .wink
            }
        }
    }
}
