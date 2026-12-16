import Foundation

/// Where the machine answers. On this Mac it may be http; anywhere else it must be https, since
/// every request carries the machine's token. Read once into a value, so nothing sends to an
/// address that wasn't checked.
public struct MachineEndpoint: Equatable, Sendable {
    /// The base every route is appended to: no query, no credentials, no slash at its end.
    public let url: URL
    /// Whether the machine is on this Mac.
    public let isLoopback: Bool

    /// The machine's own address.
    public static let `default` = MachineEndpoint(url: URL(string: "http://127.0.0.1:4318")!, isLoopback: true)

    /// Why an address can't be used.
    public enum Problem: Error, Equatable, Sendable {
        case empty
        case notAnAddress
        /// http beyond this Mac would send the token in the clear.
        case needsHTTPS(host: String)
        /// A name or password in the address; the address is kept in plain preferences.
        case hasCredentials

        /// A sentence for a person.
        public var message: String {
            switch self {
            case .empty: "Type the Harness's address, as http://127.0.0.1:4318."
            case .notAnAddress: "That isn't an address Luna can use: type it as https://machine.example.com."
            case .needsHTTPS(let host): "\(host) isn't this Mac, so its address must start with https://: Luna sends the Harness's token with every request."
            case .hasCredentials: "An address holds no name or password: the Harness's token is kept apart."
            }
        }
    }

    /// Reads what a person typed. Without a scheme it is http on this Mac and https elsewhere.
    public init(_ text: String) throws(Problem) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { throw .empty }
        guard !typed.contains(where: \.isWhitespace) else { throw .notAnAddress }
        if !typed.contains("://") {
            // Which of the two it is hangs on the host, so it is read as https first.
            let secure = try MachineEndpoint("https://" + typed)
            self = secure.isLoopback ? try MachineEndpoint("http://" + typed) : secure
            return
        }
        guard var parts = URLComponents(string: typed), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty else { throw .notAnAddress }
        guard parts.user == nil, parts.password == nil else { throw .hasCredentials }
        guard parts.query == nil, parts.fragment == nil else { throw .notAnAddress }
        let loopback = Self.isLoopback(host)
        guard scheme == "https" || loopback else { throw .needsHTTPS(host: host) }
        parts.scheme = scheme
        // One host, one spelling: what is kept for it is kept by its name.
        parts.host = host.lowercased()
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let url = parts.url else { throw .notAnAddress }
        self.init(url: url, isLoopback: loopback)
    }

    private init(url: URL, isLoopback: Bool) {
        self.url = url
        self.isLoopback = isLoopback
    }

    /// "127.0.0.1:4318": its host and port, for a person.
    public var label: String {
        let host = url.host(percentEncoded: false) ?? ""
        let shown = host.contains(":") ? "[\(host)]" : host
        return url.port.map { "\(shown):\($0)" } ?? shown
    }

    /// localhost, ::1, or four plain decimal numbers starting with 127. Any other spelling, short
    /// and octal forms included, is someone else's host.
    static func isLoopback(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name == "localhost" || name == "::1" { return true }
        let octets = name.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets[0] == "127" else { return false }
        return octets.allSatisfy { part in
            part.allSatisfy { ("0"..."9").contains($0) } && UInt8(part).map { String($0) == part } == true
        }
    }
}
