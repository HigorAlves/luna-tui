import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The links Settings → About opens.
@Suite("App links")
struct AppLinksTests {
    @Test("Every link is a page of Luna's own website")
    func linksAreOnTheSite() {
        #expect(AppLinks.website.absoluteString == "https://luna-sigma-nine.vercel.app/")
        for link in AppLinks.about {
            #expect(link.url.scheme == "https")
            #expect(link.url.host() == AppLinks.website.host())
        }
    }

    @Test("About offers the website, privacy, terms and support, each at its own page")
    func aboutPages() {
        #expect(AppLinks.about.map(\.title) == ["Website", "Privacy", "Terms", "Support"])
        #expect(AppLinks.about.map(\.url.path) == ["/", "/privacy", "/terms", "/support"])
    }
}
