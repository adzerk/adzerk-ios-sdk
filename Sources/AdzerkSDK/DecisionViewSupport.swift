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

/// What `DecisionView` does when the user taps a link in the ad.
struct AdClick: Equatable {
    /// The click URL of the decision, if the view must fire it. `nil` if the opened URL records the click itself.
    let pixelUrl: URL?

    /// The URL to open. `nil` if the scheme is not safe to open.
    let openUrl: URL?

    /** The click URL of a direct ad records the click when it is opened. The markup of a bidder links to the
        target of the bidder, so the click URL is fired separately.
     */
    init(tapped url: URL, clickUrl: URL?) {
        pixelUrl = (clickUrl != nil && clickUrl != url) ? clickUrl : nil
        openUrl = Self.isSafeToOpen(url) ? url : nil
    }

    private static func isSafeToOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else {
            return false
        }
        return !["file", "javascript", "data", "about", "blob"].contains(scheme)
    }
}
