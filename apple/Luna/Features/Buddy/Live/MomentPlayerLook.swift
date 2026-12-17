import Foundation
import BuddyEngine

extension MomentPlayer {
    /// A player for `moment`, looking as `settings` says.
    @MainActor
    convenience init(buddy: BuddyID, moment: Moment, settings: BuddySettings) {
        self.init(buddy: buddy, moment: moment, look: settings.look)
    }
}
