import Foundation

/// The terminal view's screen (Labs: Session tools), pure: a PTY's bytes read
/// into a grid of characters with their colour, as a VT100-ish terminal keeps
/// it. Text, carriage return and line feed, backspace and tab, wrap and
/// scroll (lines scrolled off kept, 2000 at most), the cursor moves, erasing,
/// SGR colours (16, 256 and true colour, bold, reset) and the alternate
/// screen the agents' TUIs draw on. Anything else is read and dropped. No
/// third-party terminal: what isn't drawn here shows in the agent's own
/// terminal (Resume in terminal).
struct TerminalScreen: Equatable, Sendable {
    enum Ink: Equatable, Sendable {
        case index(UInt8)
        case rgb(UInt8, UInt8, UInt8)
    }

    struct Cell: Equatable, Sendable {
        var char: Character = " "
        var ink: Ink? = nil
        var bold = false
    }

    private(set) var cols: Int
    private(set) var rows: Int
    private(set) var grid: [[Cell]]
    private(set) var scrollback: [[Cell]] = []
    private(set) var row = 0
    private(set) var col = 0
    static let scrollbackLimit = 2000

    private var pen = Cell()
    private var wrapPending = false
    private var saved: (row: Int, col: Int) = (0, 0)
    private var mainScreen: (grid: [[Cell]], row: Int, col: Int)? = nil

    private enum State: Equatable, Sendable { case ground, escape, csi, osc, oscEscape, charset }
    private var state = State.ground
    private var params: [UInt8] = []
    private var utf8: [UInt8] = []

    init(cols: Int = 100, rows: Int = 30) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
        grid = Array(repeating: Array(repeating: Cell(), count: self.cols), count: self.rows)
    }

    static func == (a: Self, b: Self) -> Bool { a.grid == b.grid && a.scrollback == b.scrollback && a.row == b.row && a.col == b.col }

    private var blankRow: [Cell] { Array(repeating: Cell(), count: cols) }

    /// Every line, scrolled off first: what the view draws.
    var lines: [[Cell]] { scrollback + grid }

    /// A line's text, trailing blanks cut.
    static func text(_ line: [Cell]) -> String {
        var s = String(line.map(\.char))
        while s.last == " " { s.removeLast() }
        return s
    }

    /// The screen's lines as text, for tests and a quick look.
    var screenText: [String] { grid.map(Self.text) }

    mutating func resize(cols: Int, rows: Int) {
        let c = max(1, cols), r = max(1, rows)
        grid = grid.map { line in line.count >= c ? Array(line.prefix(c)) : line + Array(repeating: Cell(), count: c - line.count) }
        self.cols = c
        while grid.count > r { scrollback.append(grid.removeFirst()); row = max(0, row - 1) }
        while grid.count < r { grid.append(blankRow) }
        self.rows = r
        row = min(row, r - 1); col = min(col, c - 1)
        trimScrollback()
    }

    mutating func feed(_ data: Data) { for b in data { byte(b) } }
    mutating func feed(_ text: String) { feed(Data(text.utf8)) }

    private mutating func byte(_ b: UInt8) {
        switch state {
        case .ground: ground(b)
        case .escape: escape(b)
        case .csi:
            if (0x40...0x7E).contains(b) { csi(final: b); state = .ground } else { params.append(b) }
        case .osc:
            if b == 0x07 { state = .ground } else if b == 0x1B { state = .oscEscape }
        case .oscEscape:
            state = b == 0x5C ? .ground : .osc
        case .charset:
            state = .ground
        }
    }

    private mutating func ground(_ b: UInt8) {
        if !utf8.isEmpty || b >= 0x80 { decode(b); return }
        switch b {
        case 0x1B: state = .escape
        case 0x0D: col = 0; wrapPending = false
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x08: col = max(0, col - 1); wrapPending = false
        case 0x09: col = min(cols - 1, (col / 8 + 1) * 8)
        case 0x00..<0x20, 0x7F: break
        default: put(Character(UnicodeScalar(b)))
        }
    }

    private mutating func decode(_ b: UInt8) {
        utf8.append(b)
        let lead = utf8[0]
        let need = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
        guard utf8.count >= need else { return }
        let s = String(decoding: utf8, as: UTF8.self)
        utf8 = []
        if let c = s.first { put(c) }
    }

    private mutating func escape(_ b: UInt8) {
        state = .ground
        switch b {
        case 0x5B: state = .csi; params = []          // [
        case 0x5D: state = .osc                       // ]
        case 0x28, 0x29: state = .charset             // ( )
        case 0x37: saved = (row, col)                 // 7
        case 0x38: (row, col) = saved                 // 8
        case 0x44: lineFeed()                         // D
        case 0x45: col = 0; lineFeed()                // E
        case 0x4D: if row > 0 { row -= 1 } else { grid.removeLast(); grid.insert(blankRow, at: 0) }  // M
        case 0x63: self = TerminalScreen(cols: cols, rows: rows)  // c
        default: break
        }
    }

    private mutating func put(_ c: Character) {
        if wrapPending { col = 0; lineFeed(); wrapPending = false }
        var cell = pen
        cell.char = c
        grid[row][col] = cell
        if col == cols - 1 { wrapPending = true } else { col += 1 }
    }

    private mutating func lineFeed() {
        wrapPending = false
        if row == rows - 1 {
            let gone = grid.removeFirst()
            if mainScreen == nil { scrollback.append(gone); trimScrollback() }
            grid.append(blankRow)
        } else {
            row += 1
        }
    }

    private mutating func trimScrollback() {
        if scrollback.count > Self.scrollbackLimit { scrollback.removeFirst(scrollback.count - Self.scrollbackLimit) }
    }

    private mutating func csi(final: UInt8) {
        let raw = String(decoding: params, as: UTF8.self)
        let privateMode = raw.hasPrefix("?")
        let numbers = raw.trimmingCharacters(in: CharacterSet(charactersIn: "?>=")).split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
        func n(_ i: Int, _ fallback: Int = 1) -> Int { i < numbers.count ? (numbers[i] ?? fallback) : fallback }
        wrapPending = false
        switch Character(UnicodeScalar(final)) {
        case "m": sgr(numbers.map { $0 ?? 0 })
        case "A": row = max(0, row - max(1, n(0)))
        case "B": row = min(rows - 1, row + max(1, n(0)))
        case "C": col = min(cols - 1, col + max(1, n(0)))
        case "D": col = max(0, col - max(1, n(0)))
        case "E": row = min(rows - 1, row + max(1, n(0))); col = 0
        case "F": row = max(0, row - max(1, n(0))); col = 0
        case "G", "`": col = min(cols - 1, max(0, n(0) - 1))
        case "d": row = min(rows - 1, max(0, n(0) - 1))
        case "H", "f": row = min(rows - 1, max(0, n(0) - 1)); col = min(cols - 1, max(0, n(1) - 1))
        case "J":
            switch n(0, 0) {
            case 0: clear(row, from: col); for r in (row + 1)..<rows { grid[r] = blankRow }
            case 1: for r in 0..<row { grid[r] = blankRow }; clear(row, to: col)
            default: grid = Array(repeating: blankRow, count: rows)
            }
        case "K":
            switch n(0, 0) {
            case 0: clear(row, from: col)
            case 1: clear(row, to: col)
            default: grid[row] = blankRow
            }
        case "X": for c in col..<min(cols, col + max(1, n(0))) { grid[row][c] = Cell() }
        case "P":
            let k = min(max(1, n(0)), cols - col)
            grid[row].removeSubrange(col..<(col + k)); grid[row] += Array(repeating: Cell(), count: k)
        case "@":
            let k = min(max(1, n(0)), cols - col)
            grid[row].insert(contentsOf: Array(repeating: Cell(), count: k), at: col); grid[row].removeLast(k)
        case "L":
            for _ in 0..<min(max(1, n(0)), rows - row) { grid.insert(blankRow, at: row); grid.removeLast() }
        case "M":
            for _ in 0..<min(max(1, n(0)), rows - row) { grid.remove(at: row); grid.append(blankRow) }
        case "s": saved = (row, col)
        case "u": (row, col) = saved
        case "h" where privateMode && [47, 1047, 1049].contains(n(0, 0)):
            if mainScreen == nil { mainScreen = (grid, row, col); grid = Array(repeating: blankRow, count: rows); row = 0; col = 0 }
        case "l" where privateMode && [47, 1047, 1049].contains(n(0, 0)):
            if let main = mainScreen { grid = main.grid; row = main.row; col = main.col; mainScreen = nil }
        default: break
        }
    }

    private mutating func clear(_ r: Int, from c: Int) { for i in c..<cols { grid[r][i] = Cell() } }
    private mutating func clear(_ r: Int, to c: Int) { for i in 0...min(c, cols - 1) { grid[r][i] = Cell() } }

    private mutating func sgr(_ codes: [Int]) {
        var i = 0
        let list = codes.isEmpty ? [0] : codes
        while i < list.count {
            let c = list[i]
            switch c {
            case 0: pen = Cell()
            case 1: pen.bold = true
            case 22: pen.bold = false
            case 30...37: pen.ink = .index(UInt8(c - 30))
            case 90...97: pen.ink = .index(UInt8(c - 90 + 8))
            case 39: pen.ink = nil
            case 38:
                if i + 2 < list.count, list[i + 1] == 5 { pen.ink = .index(UInt8(clamping: list[i + 2])); i += 2 }
                else if i + 4 < list.count, list[i + 1] == 2 {
                    pen.ink = .rgb(UInt8(clamping: list[i + 2]), UInt8(clamping: list[i + 3]), UInt8(clamping: list[i + 4])); i += 4
                }
            case 48:
                // A background colour's arguments are read and dropped: the view keeps one ground.
                if i + 1 < list.count { i += list[i + 1] == 5 ? 2 : list[i + 1] == 2 ? 4 : 0 }
            default: break
            }
            i += 1
        }
    }
}
