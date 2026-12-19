import XCTest
@testable import AdzerkSDK

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(WebKit)
import WebKit
#endif

final class DecisionViewTests: XCTestCase {

    private var rtb: PlacementDecision!
    private var raw: PlacementDecision!
    private var template: PlacementDecision!
    private var nativeRtb: PlacementDecision!
    private var inlineRtb: PlacementDecision!
    private var scriptClick: PlacementDecision!

    #if canImport(WebKit) && (canImport(UIKit) || canImport(AppKit))

    /// The time limit for the load of an ad. It only matters when a load hangs.
    private static let loadTimeout: TimeInterval = 30

    /// Starts WebKit before the first test. On a CI simulator that has just started, the first page load can take
    /// more than 20 seconds, and the first test that shows an ad would get that delay.
    override class func setUp() {
        super.setUp()
        let observer = LoadObserver()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        webView.navigationDelegate = observer
        #if canImport(UIKit)
        // iOS gives a web view that is not in a visible window a low priority. On a busy machine, the load then
        // takes minutes.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.isHidden = false
        window.addSubview(webView)
        defer { window.isHidden = true }
        #endif
        webView.loadHTMLString("<p>warm-up</p>", baseURL: nil)
        let deadline = Date().addingTimeInterval(120)
        while !observer.isDone && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(observer.isDone, "WebKit did not load a blank page in 2 minutes")
    }

    private final class LoadObserver: NSObject, WKNavigationDelegate {
        private(set) var isDone = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isDone = true
        }
    }

    #endif

    override func setUp() {
        super.setUp()
        ImpressionLog.shared.removeAll()
        do {
            let response = try AdzerkJSONDecoder().decode(PlacementResponse.self, from: Data(Self.jsonResponse.utf8))
            rtb = response.decisions["rtb"]?.first
            raw = response.decisions["raw"]?.first
            template = response.decisions["template"]?.first
            nativeRtb = response.decisions["nativeRtb"]?.first
            inlineRtb = response.decisions["inlineRtb"]?.first
            scriptClick = response.decisions["scriptClick"]?.first
        } catch {
            XCTFail("could not decode the fixture: \(error)")
        }
    }

    // MARK: - Content type

    func testRecognizesRtbContent() throws {
        let content = try XCTUnwrap(rtb.contents.first)
        XCTAssertEqual(content.type, .rtb)
        XCTAssertEqual(content.type, .other("rtb"), "rtb must stay equal to the value that earlier versions decoded")
        XCTAssertEqual(content.type?.key, "rtb")
        XCTAssertTrue(content.isRTB)
        XCTAssertTrue(rtb.isRTB)
        XCTAssertNil(content.data?["imageUrl"])
        XCTAssertTrue(content.body?.contains("https://bidder.example/creative-320x50.png") ?? false)

        XCTAssertEqual(raw.contents.first?.type, .raw)
        XCTAssertFalse(raw.contents.first?.isRTB ?? true)
        XCTAssertFalse(raw.isRTB)
    }

    // MARK: - Markup

    func testBuildsMarkupForRtbDecision() throws {
        let markup = try XCTUnwrap(AdMarkup(decision: rtb))
        let body = try XCTUnwrap(rtb.contents.first?.body)
        XCTAssertEqual(markup.html, AdMarkup.htmlPrefix + body + AdMarkup.htmlSuffix)
        XCTAssertEqual(markup.width, 320)
        XCTAssertEqual(markup.height, 50)
    }

    func testBuildsImageMarkupForDirectDecision() throws {
        let markup = try XCTUnwrap(AdMarkup(decision: raw))
        XCTAssertTrue(markup.html.contains(
            "<a href=\"https://e-23.adzerk.net/r?e=raw\"><img src=\"https://static.adzerk.net/banner.png?a=1&amp;b=2\"></a>"))
        XCTAssertEqual(markup.width, 300)
        XCTAssertEqual(markup.height, 250)
    }

    func testBuildsNoMarkupForDecisionsItCannotShow() {
        // custom template with no image
        XCTAssertNil(AdMarkup(decision: template))
        // rtb bidder answered with JSON for a native ad
        XCTAssertNil(AdMarkup(decision: nativeRtb))
    }

    // MARK: - Impression

    func testImpressionGateFiresOnceWhenLoadedAndVisible() {
        var count = 0
        let gate = ImpressionGate { count += 1 }

        gate.isLoaded = true
        XCTAssertEqual(count, 0, "must not fire before the view is visible")
        XCTAssertFalse(gate.hasFired)

        gate.isVisible = true
        XCTAssertEqual(count, 1)
        XCTAssertTrue(gate.hasFired)

        gate.isVisible = false
        gate.isVisible = true
        gate.isLoaded = true
        XCTAssertEqual(count, 1, "must fire one time only")
    }

    func testImpressionGateDoesNotFireWhenVisibleButNotLoaded() {
        var count = 0
        let gate = ImpressionGate { count += 1 }
        gate.isVisible = true
        XCTAssertEqual(count, 0)
        gate.isLoaded = true
        XCTAssertEqual(count, 1)
    }

    func testImpressionLogAcceptsEachUrlOneTime() throws {
        let log = ImpressionLog(capacity: 2)
        let first = try XCTUnwrap(URL(string: "https://e-23.adzerk.net/i.gif?e=1"))
        let second = try XCTUnwrap(URL(string: "https://e-23.adzerk.net/i.gif?e=2"))
        let third = try XCTUnwrap(URL(string: "https://e-23.adzerk.net/i.gif?e=3"))

        XCTAssertTrue(log.insert(first))
        XCTAssertFalse(log.insert(first), "the same decision must not record a second impression")
        XCTAssertTrue(log.insert(second))
        XCTAssertFalse(log.insert(second))

        // the log keeps the newest URLs only
        XCTAssertTrue(log.insert(third))
        XCTAssertTrue(log.insert(first))
    }

    // MARK: - Click

    func testTapGatePermitsOneClickForEachTap() {
        var gate = TapGate()
        XCTAssertFalse(gate.consume(at: 10), "no tap, so a script started the navigation")

        gate.recordTap(at: 10)
        XCTAssertTrue(gate.consume(at: 10.2))
        XCTAssertFalse(gate.consume(at: 10.3), "one tap permits one click")
    }

    func testTapGateDropsNavigationLongAfterTap() {
        var gate = TapGate()
        gate.recordTap(at: 10)
        XCTAssertFalse(gate.consume(at: 10 + TapGate.window + 0.1))

        gate.recordTap(at: 20)
        gate.reset()
        XCTAssertFalse(gate.consume(at: 20.1))
    }

    func testClickOnRtbAdFiresClickUrlAndOpensTheBidderLink() throws {
        let tapped = try XCTUnwrap(URL(string: "https://bidder.example/click?id=1"))
        let click = try XCTUnwrap(AdClick(tapped: tapped, clickUrl: rtb.clickUrl))
        XCTAssertEqual(click.pixelUrl?.absoluteString, "https://e-23.adzerk.net/r?e=rtb")
        XCTAssertEqual(click.openUrl, tapped)
    }

    func testClickOnDirectAdOpensClickUrlAndFiresNoPixel() throws {
        let clickUrl = try XCTUnwrap(raw.clickUrl)
        let click = try XCTUnwrap(AdClick(tapped: clickUrl, clickUrl: clickUrl))
        // the click URL records the click when it is opened; the view does not fire it a second time
        XCTAssertNil(click.pixelUrl)
        XCTAssertEqual(click.openUrl, clickUrl)
    }

    func testClickOpensHttpAndHttpsOnly() throws {
        for allowed in ["https://bidder.example/click", "http://bidder.example/click", "HTTPS://bidder.example/click"] {
            XCTAssertNotNil(AdClick(tapped: try XCTUnwrap(URL(string: allowed)), clickUrl: rtb.clickUrl), allowed)
        }
        for dropped in ["tel:+15555550100", "sms:+15555550100", "mailto:someone@example.com", "file:///private/var/mobile/secrets.plist",
                        "javascript:alert(1)", "data:text/html,x", "about:blank", "blob:https://bidder.example/1",
                        "itms-apps://apps.apple.com/app/id1", "someapp://open", "bidder.example/click"] {
            XCTAssertNil(AdClick(tapped: try XCTUnwrap(URL(string: dropped)), clickUrl: rtb.clickUrl), dropped)
        }
    }

    // MARK: - View

    #if canImport(WebKit) && (canImport(UIKit) || canImport(AppKit))

    func testCanShow() {
        XCTAssertTrue(DecisionView.canShow(rtb))
        XCTAssertTrue(DecisionView.canShow(raw))
        XCTAssertFalse(DecisionView.canShow(template))
        XCTAssertFalse(DecisionView.canShow(nativeRtb))
    }

    func testDoesNotShowCustomTemplateDecision() {
        let transport = RecordingTransport()
        let view = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        XCTAssertFalse(view.show(template, sdk: DecisionSDK(keyStore: FakeKeyStore(), transport: transport)))
        XCTAssertNil(view.decision)
        XCTAssertEqual(view.subviews.count, 0)
        XCTAssertEqual(transport.urls, [])
    }

    func testShowFiresImpressionOnceWhenLoadedInWindow() {
        let transport = RecordingTransport()
        let sdk = DecisionSDK(keyStore: FakeKeyStore(), transport: transport)
        let delegate = RecordingDelegate()
        delegate.impression = expectation(description: "impression recorded")

        let view = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        view.delegate = delegate
        let window = Self.makeWindow(with: view)

        XCTAssertTrue(view.show(inlineRtb, sdk: sdk))
        XCTAssertEqual(view.subviews.count, 1)
        XCTAssertEqual(view.intrinsicContentSize, CGSize(width: 320, height: 50))

        waitForExpectations(timeout: Self.loadTimeout, handler: nil)

        XCTAssertEqual(delegate.loadCount, 1)
        XCTAssertEqual(delegate.impressionCount, 1)
        XCTAssertEqual(transport.urls.map { $0.absoluteString }, ["https://e-23.adzerk.net/i.gif?e=inline"])

        view.clear()
        XCTAssertNil(view.decision)
        XCTAssertEqual(view.subviews.count, 0)
        _ = window
    }

    func testShowDoesNotFireImpressionOutsideWindow() {
        let transport = RecordingTransport()
        let sdk = DecisionSDK(keyStore: FakeKeyStore(), transport: transport)
        let delegate = RecordingDelegate()
        delegate.load = expectation(description: "markup loaded")

        let view = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        view.delegate = delegate
        XCTAssertTrue(view.show(inlineRtb, sdk: sdk))

        waitForExpectations(timeout: Self.loadTimeout, handler: nil)
        XCTAssertEqual(transport.urls, [], "must not fire before the view is in a window")

        let window = Self.makeWindow(with: view)
        XCTAssertEqual(transport.urls.map { $0.absoluteString }, ["https://e-23.adzerk.net/i.gif?e=inline"])
        XCTAssertEqual(delegate.impressionCount, 1)
        _ = window
    }

    func testShowRecordsOneImpressionForDecisionInReusedViews() {
        let transport = RecordingTransport()
        let sdk = DecisionSDK(keyStore: FakeKeyStore(), transport: transport)

        // the same decision three times: a view that shows it again, and a second view (a reused cell)
        var windows: [AnyObject] = []
        var delegates: [RecordingDelegate] = []
        let first = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        let second = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        for view in [first, first, second] {
            let delegate = RecordingDelegate()
            delegate.load = expectation(description: "markup loaded")
            view.delegate = delegate
            delegates.append(delegate)
            windows.append(Self.makeWindow(with: view))
            XCTAssertTrue(view.show(inlineRtb, sdk: sdk))
            waitForExpectations(timeout: Self.loadTimeout, handler: nil)
        }

        XCTAssertEqual(transport.urls.map { $0.absoluteString }, ["https://e-23.adzerk.net/i.gif?e=inline"])
        XCTAssertEqual(delegates.map { $0.impressionCount }, [1, 0, 0])
    }

    func testScriptClickWithoutTapIsDropped() {
        let transport = RecordingTransport()
        let delegate = RecordingDelegate()
        delegate.load = expectation(description: "markup loaded")

        let view = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        view.delegate = delegate
        let window = Self.makeWindow(with: view)

        // the markup calls click() on its link when it loads
        XCTAssertTrue(view.show(scriptClick, sdk: DecisionSDK(keyStore: FakeKeyStore(), transport: transport)))
        waitForExpectations(timeout: Self.loadTimeout, handler: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        XCTAssertEqual(delegate.openRequests, [], "a click() call from a script is not a click of the user")
        _ = window
    }

    #if canImport(UIKit)

    // UIKit hit-tests the view when a finger goes down, also if the touch then scrolls the page.
    func testScriptClickAfterTouchDownIsDropped() {
        final class TouchEvent: UIEvent {
            override var type: UIEvent.EventType { .touches }
        }
        let transport = RecordingTransport()
        let delegate = RecordingDelegate()
        delegate.load = expectation(description: "markup loaded")

        let view = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        view.delegate = delegate
        let window = Self.makeWindow(with: view)

        XCTAssertTrue(view.show(scriptClick, sdk: DecisionSDK(keyStore: FakeKeyStore(), transport: transport)))
        XCTAssertNotNil(view.hitTest(CGPoint(x: 10, y: 10), with: TouchEvent()))
        // Check the gate now too: after a load that takes longer than TapGate.window, a recorded touch has expired.
        var gate = view.tapGate
        XCTAssertFalse(gate.consume(), "a touch is not a tap")
        waitForExpectations(timeout: Self.loadTimeout, handler: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        XCTAssertEqual(delegate.openRequests, [], "a touch is not a tap")
        _ = window
    }

    func testTapRecognizerIsAddedOnceAndDoesNotCancelTouches() throws {
        let sdk = DecisionSDK(keyStore: FakeKeyStore(), transport: RecordingTransport())
        let view = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        view.show(inlineRtb, sdk: sdk)
        view.show(inlineRtb, sdk: sdk)

        let recognizers = try XCTUnwrap(view.gestureRecognizers)
        XCTAssertEqual(recognizers.count, 1)
        let recognizer = try XCTUnwrap(recognizers.first as? UITapGestureRecognizer)
        XCTAssertFalse(recognizer.cancelsTouchesInView, "the web view must get the touches")
    }

    #endif

    func testNavigationAfterTapIsAClick() throws {
        let transport = RecordingTransport()
        let delegate = RecordingDelegate()
        delegate.load = expectation(description: "markup loaded")

        let view = DecisionView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        view.delegate = delegate
        let window = Self.makeWindow(with: view)

        // Load first, because a slow load can take longer than TapGate.window.
        XCTAssertTrue(view.show(scriptClick, sdk: DecisionSDK(keyStore: FakeKeyStore(), transport: transport)))
        waitForExpectations(timeout: Self.loadTimeout, handler: nil)
        XCTAssertEqual(delegate.openRequests, [], "no tap yet")

        // the same click() call as in the markup, but a tap came before it
        delegate.open = expectation(description: "click reported")
        let webView = try XCTUnwrap(view.subviews.first as? WKWebView)
        view.tapGate.recordTap()
        webView.evaluateJavaScript("document.getElementById('link').click()")
        waitForExpectations(timeout: 10, handler: nil)

        XCTAssertEqual(delegate.openRequests.map { $0.absoluteString }, ["https://e-23.adzerk.net/r?e=script"])
        _ = window
    }

    private static func makeWindow(with view: DecisionView) -> AnyObject {
        #if canImport(UIKit)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.isHidden = false
        window.addSubview(view)
        return window
        #else
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        return window
        #endif
    }

    private final class RecordingDelegate: DecisionViewDelegate {
        var load: XCTestExpectation?
        var impression: XCTestExpectation?
        var open: XCTestExpectation?
        var loadCount = 0
        var impressionCount = 0
        var openRequests: [URL] = []

        func decisionViewDidLoad(_ view: DecisionView) {
            loadCount += 1
            load?.fulfill()
        }

        func decisionViewDidRecordImpression(_ view: DecisionView) {
            impressionCount += 1
            impression?.fulfill()
        }

        // The app opens the URL itself, so the test opens no browser.
        func decisionView(_ view: DecisionView, shouldOpen url: URL) -> Bool {
            openRequests.append(url)
            open?.fulfill()
            return false
        }
    }

    #endif

    /// Records the URL of each request and sends nothing to the network.
    private final class RecordingTransport: Transport {
        var urls: [URL] = []

        func send(_ request: URLRequest, completion: @escaping (Result<Data, AdzerkError>) -> Void) {
            if let url = request.url {
                urls.append(url)
            }
            completion(.success(Data()))
        }

        func send<T>(_ request: URLRequest, decode: @escaping (Data) throws -> T, completion: @escaping (Result<T, AdzerkError>) -> Void) {
            completion(.failure(.invalidResponse))
        }

        #if swift(>=5.5)

        @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
        func send(_ request: URLRequest) async -> Result<Data, AdzerkError> {
            .failure(.invalidResponse)
        }

        @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
        func send<T>(_ request: URLRequest, decode: @escaping (Data) throws -> T) async -> Result<T, AdzerkError> {
            .failure(.invalidResponse)
        }

        #endif
    }

    // Hand-made decisions. "rtb" has the shape that the ad server returns for a programmatic ad with HTML markup:
    // the body is the markup from the bidder with tracking pixels appended, and data has no imageUrl.
    private static let jsonResponse = """
    {
      "user": { "key": "ad39231daeb043f2a9610414f08394b5" },
      "decisions": {
        "rtb": {
          "adId": 111, "creativeId": 222, "flightId": 333, "campaignId": 444,
          "clickUrl": "https://e-23.adzerk.net/r?e=rtb",
          "contents": [
            {
              "type": "rtb",
              "body": "<img src='https://bidder.example/imp?price=1.23' width='1' height='1'><a href='https://bidder.example/click?id=1' target='_blank'><img src='https://bidder.example/creative-320x50.png' width='320' height='50'></a><script src='https://bidder.example/adchoices.js'></script><img src='https://partner.example/win?price=1.23'>",
              "data": { "height": 50, "width": 320 }
            }
          ],
          "height": 50, "width": 320,
          "events": [],
          "impressionUrl": "https://e-23.adzerk.net/i.gif?e=rtb"
        },
        "raw": {
          "adId": 112, "creativeId": 223, "flightId": 334, "campaignId": 445,
          "clickUrl": "https://e-23.adzerk.net/r?e=raw",
          "contents": [
            {
              "type": "raw",
              "body": "",
              "data": { "height": 250, "width": 300, "imageUrl": "https://static.adzerk.net/banner.png?a=1&b=2", "ctTitle": "Weekly deals" }
            }
          ],
          "events": [],
          "impressionUrl": "https://e-23.adzerk.net/i.gif?e=raw"
        },
        "template": {
          "adId": 113, "creativeId": 224, "flightId": 335, "campaignId": 446,
          "clickUrl": "https://e-23.adzerk.net/r?e=template",
          "contents": [
            {
              "type": "raw",
              "body": "",
              "data": { "height": 250, "width": 300, "ctTitle": "Weekly deals", "ctBody": "Save now" }
            }
          ],
          "events": [],
          "impressionUrl": "https://e-23.adzerk.net/i.gif?e=template"
        },
        "nativeRtb": {
          "adId": 114, "creativeId": 225, "flightId": 336, "campaignId": 447,
          "clickUrl": "https://e-23.adzerk.net/r?e=native",
          "contents": [
            {
              "type": "rtb",
              "body": "{\\"title\\":\\"Weekly deals\\"}",
              "data": { "height": 250, "width": 300, "rtb": { "pixels": ["https://partner.example/win"] } }
            }
          ],
          "events": [],
          "impressionUrl": "https://e-23.adzerk.net/i.gif?e=native"
        },
        "inlineRtb": {
          "adId": 115, "creativeId": 226, "flightId": 337, "campaignId": 448,
          "clickUrl": "https://e-23.adzerk.net/r?e=inline",
          "contents": [
            {
              "type": "rtb",
              "body": "<a href='https://bidder.example/click?id=1'>Weekly deals</a>",
              "data": { "height": 50, "width": 320 }
            }
          ],
          "events": [],
          "impressionUrl": "https://e-23.adzerk.net/i.gif?e=inline"
        },
        "scriptClick": {
          "adId": 116, "creativeId": 227, "flightId": 338, "campaignId": 449,
          "clickUrl": "https://e-23.adzerk.net/r?e=script",
          "contents": [
            {
              "type": "html",
              "body": "<a id='link' href='https://e-23.adzerk.net/r?e=script'>Weekly deals</a><script>document.getElementById('link').click()</script>",
              "data": { "height": 50, "width": 320 }
            }
          ],
          "events": [],
          "impressionUrl": "https://e-23.adzerk.net/i.gif?e=script"
        }
      }
    }
    """
}
