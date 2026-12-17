import SwiftUI

/// The window's own measures and inks, shared by the bands, the header and the thread.
public enum WindowChrome {
    public nonisolated static let bandHeight: CGFloat = 56
    /// Under a band: black at 7 %, white at 8 % in the dark.
    public static let hairline = dynamic(light: (0, 0, 0, 0.07), dark: (1, 1, 1, 0.08))
    /// A chip or card that sits on the page: white, or a lift of the dark page.
    public static let raised = dynamic(light: (1, 1, 1, 1), dark: (1, 1, 1, 0.06))

    private static func dynamic(light: (CGFloat, CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
    }
}
