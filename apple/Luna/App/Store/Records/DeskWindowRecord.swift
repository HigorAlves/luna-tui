import Foundation
import SwiftData

/// One window of a desk: whose it is, which of that app's windows (front to
/// back), on which display, and where as shares of that display's usable area.
///
/// CloudKit's rules: every property defaulted, nothing unique.
@Model
final class DeskWindowRecord {
    var bundleId: String = ""
    /// What Settings shows; the bundle is what is matched.
    var appName: String = ""
    /// 0 for the app's frontmost window, 1 for the one behind it, and so on.
    var orderInApp: Int = 0
    /// Index in `DisplayOrder`.
    var displayIndex: Int = 0
    var x: Double = 0
    var y: Double = 0
    var w: Double = 0
    var h: Double = 0
    var desk: DeskRecord?

    init(bundleId: String = "", appName: String = "", orderInApp: Int = 0, displayIndex: Int = 0,
         x: Double = 0, y: Double = 0, w: Double = 0, h: Double = 0) {
        self.bundleId = bundleId
        self.appName = appName
        self.orderInApp = orderInApp
        self.displayIndex = displayIndex
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}
