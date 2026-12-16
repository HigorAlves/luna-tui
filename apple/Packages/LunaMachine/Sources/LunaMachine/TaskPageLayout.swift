import Foundation

/// The full task page's zones for a window width, in points. Below the breakpoint the page is its column and its 320 rail; from it,
/// two zones: the workspace (the tabs, the ticket's own text under Detail, all the leftover width) and the rail. On a very wide window the
/// body stops growing and is centred. Pure: the view lays itself out from this, so a resize only changes the numbers.
public enum TaskPageLayout {
    public static let breakpoint = 1500.0
    public static let wideRail = 300.0
    public static let narrowRail = 320.0
    public static let maxBody = 2200.0
    /// Room at either edge of the body, and between its zones.
    public static let gutter = 24.0

    public struct Zones: Equatable, Sendable {
        public let isWide: Bool
        public let brief: Double
        public let workspace: Double
        public let rail: Double
        /// The width the body takes, gutters included; the narrow column's is the window less its rail.
        public let total: Double
        /// The single column's width, narrow only.
        public let main: Double
    }

    public static func zones(width: Double) -> Zones {
        guard width >= breakpoint else {
            return Zones(isWide: false, brief: 0, workspace: 0, rail: narrowRail, total: width, main: width - narrowRail - 1)
        }
        let total = min(width, maxBody)
        // Two edges and the gap between the two zones.
        let workspace = total - 3 * gutter - wideRail
        return Zones(isWide: true, brief: 0, workspace: workspace, rail: wideRail, total: total, main: 0)
    }
}
