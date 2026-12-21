//
//  DecisionViewSupport.swift
//  AdzerkSDK
//

import Foundation

/// The HTML document and the size that `DecisionView` uses to show a decision.
struct AdMarkup {
    static let htmlPrefix = "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
        + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\">"
        + "<style>html,body{margin:0;padding:0;background:transparent;}img{max-width:100%;height:auto;}</style>"
        + "</head><body>"
    static let htmlSuffix = "</body></html>"

    /// Origin of the ad document. It lets protocol-relative URLs in the markup resolve to https, and it is not a real host.
    static let baseURL = URL(string: "https://decision-view.invalid/")!

    /// Complete HTML document for the ad
    let html: String

    /// Creative size in points, if the decision gives it
    let width: Int?
    let height: Int?

    /** Makes the markup for the first content of the decision. Returns `nil` if the SDK cannot show the decision.
     - `rtb` content: the body from the bidder, if it is HTML (not JSON for a native ad, not VAST)
     - `html` content: the rendered body
     - other content with an `imageUrl`: an image that links to the click URL
     */
    init?(decision: PlacementDecision) {
        guard let content = decision.contents.first,
              let body = Self.body(for: content, clickUrl: decision.clickUrl) else {
            return nil
        }
        html = Self.htmlPrefix + body + Self.htmlSuffix
        width = Self.dimension(content.data?["width"])
        height = Self.dimension(content.data?["height"])
    }

    private static func body(for content: PlacementDecision.Content, clickUrl: URL?) -> String? {
        if content.isRTB {
            guard let body = content.body, isHTML(body) else {
                return nil
            }
            return body
        }
        if content.type == .html, let body = content.body, !body.isEmpty {
            return body
        }
        guard case .string(let imageUrl)? = content.data?["imageUrl"], !imageUrl.isEmpty else {
            return nil
        }
        let image = "<img src=\"\(escape(imageUrl))\">"
        guard let clickUrl = clickUrl else {
            return image
        }
        return "<a href=\"\(escape(clickUrl.absoluteString))\">\(image)</a>"
    }

    /// A bidder can also answer with JSON (native ad) or VAST (video). A web view cannot show those as they are.
    private static func isHTML(_ body: String) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && !trimmed.hasPrefix("{")
            && !trimmed.hasPrefix("[")
            && !trimmed.hasPrefix("<?xml")
            && !trimmed.hasPrefix("<VAST")
    }

    private static func dimension(_ value: AnyCodable?) -> Int? {
        switch value {
        case .int(let int)? where int > 0: return int
        case .float(let float)? where float > 0: return Int(float)
        default: return nil
        }
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Calls `fire` one time, the first time that the ad is loaded and visible together.
final class ImpressionGate {
    private let fire: () -> Void
    private(set) var hasFired = false

    var isLoaded = false {
        didSet { fireIfShown() }
    }

    var isVisible = false {
        didSet { fireIfShown() }
    }

    init(fire: @escaping () -> Void) {
        self.fire = fire
    }

    private func fireIfShown() {
        guard isLoaded, isVisible, !hasFired else {
            return
        }
        hasFired = true
        fire()
    }
}

/** Remembers the impression URLs that the SDK fired in this process. An impression URL identifies one decision,
    so a decision that is shown again (for example in a reused table view cell) records one impression only.
    Use on the main thread.
 */
final class ImpressionLog {
    static let shared = ImpressionLog()

    private let capacity: Int
    private var urls = Set<URL>()
    private var order: [URL] = []

    init(capacity: Int = 1000) {
        self.capacity = capacity
    }

    /// Adds the URL. Returns `true` the first time for a URL, and `false` if the URL is in the log.
    func insert(_ url: URL) -> Bool {
        guard urls.insert(url).inserted else {
            return false
        }
        order.append(url)
        if order.count > capacity {
            urls.remove(order.removeFirst())
        }
        return true
    }

    func removeAll() {
        urls.removeAll()
        order.removeAll()
    }
}

/** Decides if a navigation in the ad document comes from the user. A script in the markup can activate a link
    without a tap, and the web view reports that as an activated link too. A navigation counts as a click only
    if a tap on the view came a short time before it, and each tap permits one click. A touch that scrolls the
    page or a long press is not a tap.
 */
struct TapGate {
    /// The longest time between a tap and the navigation that it starts
    static let window: TimeInterval = 3

    private var lastTap: TimeInterval?

    mutating func recordTap(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastTap = time
    }

    /// Returns `true` if a tap permits a click now. The tap is then used.
    mutating func consume(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let tap = lastTap else {
            return false
        }
        lastTap = nil
        return time >= tap && time - tap <= Self.window
    }

    mutating func reset() {
        lastTap = nil
    }
}

/// What `DecisionView` does when the user taps a link in the ad.
struct AdClick: Equatable {
    /// The schemes that the view opens. All other schemes (for example `tel`, `sms`, `file`, custom app schemes)
    /// are dropped.
    static let allowedSchemes: Set<String> = ["http", "https"]

    /// The click URL of the decision, if the view must fire it. `nil` if the opened URL records the click itself.
    let pixelUrl: URL?

    /// The URL to open
    let openUrl: URL

    /** Returns `nil` if the scheme of the URL is not in `allowedSchemes`. The view then opens nothing and
        records no click.

        The click URL of a direct ad records the click when it is opened. The markup of a bidder links to the
        target of the bidder, so the click URL is fired separately.
     */
    init?(tapped url: URL, clickUrl: URL?) {
        guard let scheme = url.scheme?.lowercased(), Self.allowedSchemes.contains(scheme) else {
            return nil
        }
        pixelUrl = (clickUrl != nil && clickUrl != url) ? clickUrl : nil
        openUrl = url
    }
}
