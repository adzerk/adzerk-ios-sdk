//
//  DecisionView.swift
//  AdzerkSDK
//

#if canImport(WebKit) && (canImport(UIKit) || canImport(AppKit))

import Foundation
import WebKit

#if canImport(UIKit)
import UIKit
public typealias DecisionViewBase = UIView
#else
import AppKit
public typealias DecisionViewBase = NSView
#endif

/// Receives the events of a `DecisionView`. All methods are optional.
public protocol DecisionViewDelegate: AnyObject {
    /// The ad markup is loaded.
    func decisionViewDidLoad(_ view: DecisionView)

    /// The view fired the impression URL of the decision.
    func decisionViewDidRecordImpression(_ view: DecisionView)

    /** The user tapped the ad. The click is recorded in all cases.
     - Parameter url: the URL that the ad wants to open. For a direct ad this is the click URL of the decision,
       which redirects to the target.
     - Returns: `true` to let the view open the URL; `false` if the app opens it itself.
     */
    func decisionView(_ view: DecisionView, shouldOpen url: URL) -> Bool
}

public extension DecisionViewDelegate {
    func decisionViewDidLoad(_ view: DecisionView) {}
    func decisionViewDidRecordImpression(_ view: DecisionView) {}
    func decisionView(_ view: DecisionView, shouldOpen url: URL) -> Bool { true }
}

/** A view that shows a `PlacementDecision` and records its impression. It works for an ad from a programmatic
    (RTB) partner and for a direct ad.

    The view renders the ad markup in a `WKWebView` that has the size of the creative, so the pixels and scripts
    of the bidder run. It fires the impression URL of the decision one time, when the markup is loaded and the view
    is in a window and not hidden. When the user taps a link in the ad, the view records the click and opens the target.

    Use of this view is optional. An app that reads the `PlacementDecision` and calls
    `DecisionSDK.recordImpression(pixelURL:)` itself continues to work.
 */
public final class DecisionView: DecisionViewBase, WKNavigationDelegate, WKUIDelegate {

    public weak var delegate: DecisionViewDelegate?

    /// The decision that the view shows
    public private(set) var decision: PlacementDecision?

    private var sdk: DecisionSDK?
    private var webView: WKWebView?
    private var impressionGate: ImpressionGate?
    private var creativeSize: CGSize?

    /// `true` if `show(_:sdk:)` can render the decision: an `rtb` content with HTML markup, an `html` content,
    /// or a content with an `imageUrl`.
    public static func canShow(_ decision: PlacementDecision) -> Bool {
        AdMarkup(decision: decision) != nil
    }

    /** Shows the decision in this view and replaces the ad that the view showed before. Call on the main thread.
     - Parameters:
       - decision: the ad to show
       - sdk: used to fire the impression and click URLs
     - Returns: `false` if the view cannot render the decision. The view is then empty and fires no impression.
     */
    @discardableResult
    public func show(_ decision: PlacementDecision, sdk: DecisionSDK) -> Bool {
        clear()

        guard let markup = AdMarkup(decision: decision) else {
            return false
        }

        self.decision = decision
        self.sdk = sdk
        impressionGate = ImpressionGate { [weak self] in
            self?.recordImpression()
        }

        // JavaScript stays on (the default): the markup of a bidder has scripts (AdChoices, measurement).
        // The markup gets no message handler, so it cannot call app code.
        let configuration = WKWebViewConfiguration()
        #if canImport(UIKit)
        configuration.allowsInlineMediaPlayback = true
        #endif

        let webView = WKWebView(frame: bounds, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        #if canImport(UIKit)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        #endif
        addSubview(webView)

        if let width = markup.width, let height = markup.height {
            creativeSize = CGSize(width: width, height: height)
            NSLayoutConstraint.activate([
                webView.widthAnchor.constraint(equalToConstant: CGFloat(width)),
                webView.heightAnchor.constraint(equalToConstant: CGFloat(height)),
                webView.centerXAnchor.constraint(equalTo: centerXAnchor),
                webView.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        } else {
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: trailingAnchor),
                webView.topAnchor.constraint(equalTo: topAnchor),
                webView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
        invalidateIntrinsicContentSize()

        self.webView = webView
        webView.loadHTMLString(markup.html, baseURL: AdMarkup.baseURL)
        return true
    }

    /// Removes the ad and releases the web view.
    public func clear() {
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        impressionGate = nil
        decision = nil
        sdk = nil
        creativeSize = nil
        invalidateIntrinsicContentSize()
    }

    public override var intrinsicContentSize: CGSize {
        creativeSize ?? super.intrinsicContentSize
    }

    // MARK: - Impression

    private func recordImpression() {
        guard let sdk = sdk, let impressionUrl = decision?.impressionUrl else {
            return
        }
        sdk.recordImpression(pixelURL: impressionUrl)
        delegate?.decisionViewDidRecordImpression(self)
    }

    private func updateVisibility() {
        impressionGate?.isVisible = window != nil && !isHiddenOrHasHiddenAncestor
    }

    #if canImport(UIKit)
    private var isHiddenOrHasHiddenAncestor: Bool {
        var view: UIView? = self
        while let current = view {
            if current.isHidden {
                return true
            }
            view = current.superview
        }
        return false
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        updateVisibility()
    }

    public override var isHidden: Bool {
        didSet { updateVisibility() }
    }
    #else
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateVisibility()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        updateVisibility()
    }
    #endif

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, let gate = impressionGate, !gate.isLoaded else {
            return
        }
        delegate?.decisionViewDidLoad(self)
        updateVisibility()
        gate.isLoaded = true
    }

    // The ad document never navigates inside the web view. A link that the user tapped is a click; a navigation
    // that the user did not start (a redirect from a script) is dropped.
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let targetFrame = navigationAction.targetFrame, !targetFrame.isMainFrame {
            decisionHandler(.allow)
            return
        }
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if navigationAction.navigationType == .linkActivated {
            handleClick(url)
            decisionHandler(.cancel)
            return
        }
        // the first load of the ad document
        let isAdDocument = url == AdMarkup.baseURL || url.absoluteString == "about:blank"
        decisionHandler(isAdDocument ? .allow : .cancel)
    }

    // MARK: - WKUIDelegate

    // A link with target="_blank", or window.open() after a tap
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            handleClick(url)
        }
        return nil
    }

    // MARK: - Click

    private func handleClick(_ url: URL) {
        let click = AdClick(tapped: url, clickUrl: decision?.clickUrl)
        if let pixelUrl = click.pixelUrl {
            sdk?.firePixel(url: pixelUrl) { _ in }
        }
        guard let openUrl = click.openUrl else {
            return
        }
        if let delegate = delegate, !delegate.decisionView(self, shouldOpen: openUrl) {
            return
        }
        #if canImport(UIKit)
        UIApplication.shared.open(openUrl, options: [:], completionHandler: nil)
        #else
        NSWorkspace.shared.open(openUrl)
        #endif
    }
}

#endif
