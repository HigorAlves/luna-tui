import Foundation

/// One request run to its end by the rules: auth added, a 401 renewed once, a rate limit and a
/// server error waited out as the policy says. It never reads or words a failure: the answer
/// comes back, whatever its status, for the caller to turn into its own errors.
public struct HTTPClient: Sendable {
    public struct Reply: Sendable {
        public var data: Data
        public var response: HTTPURLResponse
        /// True when a 401 came back after the one renewal (or with nothing to renew).
        public var signInRefused: Bool
        /// For a final rate-limited answer: the seconds it asked to wait (or the fallback).
        public var throttleWait: TimeInterval?
        public var status: Int { response.statusCode }
        public var isSuccess: Bool { (200..<300).contains(status) }
    }

    private let transport: any HTTPTransport
    private let auth: AuthProvider?
    private let retry: RetryPolicy
    private let log: HTTPLog
    private let sleep: @Sendable (Duration) async -> Void

    public init(transport: any HTTPTransport = URLSessionTransport(), auth: AuthProvider? = nil, retry: RetryPolicy = .none,
                log: HTTPLog = .silent, sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.transport = transport
        self.auth = auth
        self.retry = retry
        self.log = log
        self.sleep = sleep
    }

    public func send(_ endpoint: Endpoint) async throws -> Reply {
        let base = try endpoint.urlRequest()
        var token = try await auth?.current()
        var renewed = false
        var rateWaits = 0
        var serverRetries = 0
        while true {
            var request = base
            if let auth, let token { request.setValue(auth.header(for: token), forHTTPHeaderField: auth.headerName) }
            let data: Data
            let response: HTTPURLResponse
            do { (data, response) = try await transport.send(request) } catch {
                log(request, status: 0)
                throw error
            }
            log(request, status: response.statusCode)
            let status = response.statusCode
            if status == 401, let auth {
                guard !renewed else { return Reply(data: data, response: response, signInRefused: true, throttleWait: nil) }
                renewed = true
                guard let fresh = try await auth.renewed() else {
                    return Reply(data: data, response: response, signInRefused: true, throttleWait: nil)
                }
                token = fresh
                continue
            }
            if let limit = retry.rateLimit, limit.statuses.contains(status) {
                let wait = limit.wait(for: response, waitsSoFar: rateWaits)
                guard let wait, limit.allows(wait: wait, waitsSoFar: rateWaits) else {
                    return Reply(data: data, response: response, signInRefused: false, throttleWait: wait)
                }
                rateWaits += 1
                await sleep(.milliseconds(Int(wait * 1000)))
                try Task.checkCancellation()
                continue
            }
            if (500..<600).contains(status), serverRetries < retry.serverErrorBackoff.count {
                await sleep(retry.serverErrorBackoff[serverRetries])
                serverRetries += 1
                try Task.checkCancellation()
                continue
            }
            return Reply(data: data, response: response, signInRefused: false, throttleWait: nil)
        }
    }
}
