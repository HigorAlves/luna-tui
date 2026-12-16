import Foundation

/// Where Luna's own pages live. The one place the website's address is written.
enum AppLinks {
    static let website = URL(string: "https://luna-sigma-nine.vercel.app/")!

    struct Link {
        let title: String
        let symbol: String
        let url: URL
    }

    /// The pages Settings → About opens.
    static let about: [Link] = [
        Link(title: "Website", symbol: "globe", url: website),
        Link(title: "Privacy", symbol: "hand.raised", url: page("privacy")),
        Link(title: "Terms", symbol: "doc.plaintext", url: page("terms")),
        Link(title: "Support", symbol: "questionmark.circle", url: page("support")),
    ]

    /// The Sparkle feed (`SUFeedURL` in project.yml): the site proxies it from Blob,
    /// so the address installed copies ask stays Luna's own.
    static let updatesFeed = website.appending(path: "updates/appcast.xml")

    private static func page(_ path: String) -> URL { website.appending(path: path) }
}
