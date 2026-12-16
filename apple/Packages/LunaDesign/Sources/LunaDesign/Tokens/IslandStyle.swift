import Foundation

/// The island's shared greys and the one meter scale.
public enum IslandStyle {
    /// Quiet text and idle marks: the palette's grey.
    public static var quietHex: String { StateInk.idle }

    /// The one meter scale: under 60 % green, then amber, red from 85 %.
    /// Context, plan limits and focus targets all read it.
    public static func meterHex(_ percent: Int) -> String {
        percent < 60 ? StateInk.finished : percent < 85 ? StateInk.approval : StateInk.error
    }
}
