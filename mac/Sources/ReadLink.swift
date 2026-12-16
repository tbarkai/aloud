import Foundation

/// `aloud://read?text=…&reader=shown|hidden`, for other apps to send text and
/// say whether the reader opens.
struct ReadLink {
    let text: String
    /// Nil when the link doesn't say, which leaves it to the setting.
    let showReader: Bool?

    /// Nil for a link that isn't a read, or has no text to read.
    init?(_ url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { name in query.first { $0.name == name }?.value }
        guard url.host == "read",
              let text = value("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        self.text = text
        switch value("reader") {
        case "shown": showReader = true
        case "hidden": showReader = false
        default: showReader = nil
        }
    }
}
