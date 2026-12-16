import Foundation

/// How a client answers a failure, as a value: waits for 5xx, a `Retry-After` for 429 and 503.
public struct RetryPolicy: Sendable, Equatable {
    /// Waits before each retry of a server error (5xx that is not rate-limiting): `[1 s, 3 s]` is
    /// "retry after 1 s, then after 3 s, then give the answer". Empty: never retried.
    public var serverErrorBackoff: [Duration]
    public var rateLimit: RateLimit?

    public init(serverErrorBackoff: [Duration] = [], rateLimit: RateLimit? = nil) {
        self.serverErrorBackoff = serverErrorBackoff
        self.rateLimit = rateLimit
    }

    public static let none = RetryPolicy()

    /// A rate limit waited out: how often, for how long at most, and what to do with no header.
    public struct RateLimit: Sendable, Equatable {
        public var statuses: Set<Int>
        /// How many waits one call makes before it gives the answer.
        public var maxWaits: Int
        /// The longest wait made inline; a longer one is handed back.
        public var cap: TimeInterval?
        /// With no usable `Retry-After`: wait `base^(waits + 1)` seconds; nil: don't wait.
        public var fallbackExponentialBase: Double?

        public init(statuses: Set<Int> = [429], maxWaits: Int = 1, cap: TimeInterval? = nil, fallbackExponentialBase: Double? = nil) {
            self.statuses = statuses
            self.maxWaits = maxWaits
            self.cap = cap
            self.fallbackExponentialBase = fallbackExponentialBase
        }

        /// Seconds this answer asks to wait: its `Retry-After`, else the fallback, else nil.
        public func wait(for response: HTTPURLResponse, waitsSoFar: Int) -> TimeInterval? {
            if let header = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init), header.isFinite, header >= 0 {
                return header
            }
            return fallbackExponentialBase.map { pow($0, Double(waitsSoFar + 1)) }
        }

        /// Whether this wait is made inline.
        public func allows(wait: TimeInterval, waitsSoFar: Int) -> Bool {
            waitsSoFar < maxWaits && wait <= (cap ?? .infinity)
        }
    }

    /// 5xx retried after 1 s, then 3 s; 429 waits its `Retry-After` once.
    public static let backoffThenRetryAfterOnce = RetryPolicy(serverErrorBackoff: [.seconds(1), .seconds(3)],
                                                              rateLimit: RateLimit(maxWaits: 1))

    /// 429 waited once, only if it asks for `cap` seconds or fewer.
    public static func waitOnce(upTo cap: TimeInterval) -> RetryPolicy {
        RetryPolicy(rateLimit: RateLimit(maxWaits: 1, cap: cap))
    }

    /// 429 and 503 waited as asked (exponential without a header), `maxWaits` times at most, up
    /// to `cap` seconds each.
    public static func retryAfter(cap: TimeInterval, maxWaits: Int = 2) -> RetryPolicy {
        RetryPolicy(rateLimit: RateLimit(statuses: [429, 503], maxWaits: maxWaits, cap: cap, fallbackExponentialBase: 2))
    }
}
