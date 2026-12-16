import Foundation

public enum Paging {
    /// Walks a listing: `fetch` is handed where to start (a cursor, a `nextLink`, a `startAt`) and
    /// returns that page's items and where the next page starts, nil at the end. At most
    /// `max(1, min(pages, limit))` pages.
    public static func collect<Item, Position>(from start: Position, pages: Int, limit: Int = .max,
                                               fetch: (Position) async throws -> (items: [Item], next: Position?)) async throws -> [Item] {
        var all: [Item] = []
        var position: Position? = start
        var n = 0
        while let current = position, n < max(1, min(pages, limit)) {
            let page = try await fetch(current)
            all += page.items
            position = page.next
            n += 1
        }
        return all
    }

    /// `startAt` paging: the next page starts after what has been read, until `total`.
    public static func nextStart(startAt: Int, count: Int, total: Int?) -> Int? {
        guard count > 0 else { return nil }
        let next = startAt + count
        if let total, next >= total { return nil }
        return next
    }
}
