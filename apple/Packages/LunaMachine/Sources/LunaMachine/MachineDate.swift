import Foundation

/// The backend's times: ISO 8601, with or without a fraction.
public enum MachineDate {
    public static func read(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
    }
    public static func text(_ date: Date) -> String { date.formatted(.iso8601) }
}

extension KeyedDecodingContainer {
    func date(_ key: Key) -> Date? { MachineDate.read(lenient(String.self, key)) }
}
