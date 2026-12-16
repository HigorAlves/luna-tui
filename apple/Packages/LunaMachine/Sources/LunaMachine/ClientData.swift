import Foundation

/// Luna's own data kept on the machine (`settings/planner`'s `client`, a planner project's `client`): the
/// machine stores it as JSON and caps it, so Luna refuses a larger one before sending, in words.
public enum ClientData {
    /// The machine's cap on one `client` object.
    public static let limit = 16 * 1024

    /// Why `value` can't be sent; nil when it fits.
    public static func refusal(_ value: WireValue, what: String) -> String? {
        let size = (try? JSONEncoder().encode(value).count) ?? 0
        return size > limit ? "\(what) is too large to keep on the Harness (\(size / 1024) KB of 16 KB). Nothing was sent." : nil
    }
}
