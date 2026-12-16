import Foundation

/// What a log may hear of a call: its method, its path (no query, no host) and its status.
/// Never a header, a body or a token: there is nowhere in the type to put one.
public struct HTTPLog: Sendable {
    public struct Entry: Sendable, Equatable {
        public var method: String
        public var path: String
        /// 0 when the call never got an answer.
        public var status: Int
    }

    private let record: @Sendable (Entry) -> Void

    public init(_ record: @escaping @Sendable (Entry) -> Void) { self.record = record }

    public static let silent = HTTPLog { _ in }

    func callAsFunction(_ request: URLRequest, status: Int) {
        record(Entry(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", status: status))
    }
}
