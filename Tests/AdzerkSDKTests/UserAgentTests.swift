import XCTest
@testable import AdzerkSDK

/// Records each request that the session sends, and answers with an empty JSON object.
final class RecordingURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var recorded: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        recorded = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        Self.lock.unlock()

        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A custom transport that records the requests it is asked to send.
final class RecordingTransport: Transport {
    var requests: [URLRequest] = []

    func send(_ request: URLRequest, completion: @escaping (Result<Data, AdzerkError>) -> Void) {
        requests.append(request)
        completion(.success(Data("{}".utf8)))
    }

    func send<T>(_ request: URLRequest, decode: @escaping (Data) throws -> T, completion: @escaping (Result<T, AdzerkError>) -> Void) {
        requests.append(request)
        do {
            completion(.success(try decode(Data("{}".utf8))))
        } catch {
            completion(.failure(.otherError(error)))
        }
    }

    #if swift(>=5.5)

    @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
    func send(_ request: URLRequest) async -> Result<Data, AdzerkError> {
        requests.append(request)
        return .success(Data("{}".utf8))
    }

    @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
    func send<T>(_ request: URLRequest, decode: @escaping (Data) throws -> T) async -> Result<T, AdzerkError> {
        requests.append(request)
        do {
            return .success(try decode(Data("{}".utf8)))
        } catch {
            return .failure(.otherError(error))
        }
    }

    #endif
}

final class UserAgentTests: XCTestCase {
    private let pixelURL = URL(string: "https://e-9792.adzerk.net/r?e=abc")!
    private let customUserAgent = "MyApp/1.0 (iPhone; iOS 18.5)"

    override func setUp() {
        super.setUp()
        DecisionSDK.defaultNetworkId = 9792
        DecisionSDK.defaultSiteId = 306998
        RecordingURLProtocol.reset()
    }

    private func os(_ major: Int, _ minor: Int, _ patch: Int = 0) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
    }

    private func makeSDK(userAgent: String? = nil) -> DecisionSDK {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        return DecisionSDK(
            keyStore: FakeKeyStore(),
            transport: nil,
            queue: .main,
            requestTimeout: 5,
            userAgent: userAgent,
            baseConfiguration: configuration)
    }

    /// Waits until the stub protocol has recorded `count` requests, then returns them.
    private func recordedRequests(_ count: Int) -> [URLRequest] {
        let deadline = Date().addingTimeInterval(5)
        while RecordingURLProtocol.requests.count < count && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return RecordingURLProtocol.requests
    }

    // MARK: - Default value

    func testUserAgentForiPhone() {
        XCTAssertEqual(
            UserAgent.make(platform: .iOS, machine: "iPhone15,2", osVersion: os(18, 5)),
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148")
    }

    func testUserAgentForiPad() {
        XCTAssertEqual(
            UserAgent.make(platform: .iOS, machine: "iPad13,1", osVersion: os(17, 6, 1)),
            "Mozilla/5.0 (iPad; CPU OS 17_6_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148")
    }

    func testUserAgentForiPodTouch() {
        XCTAssertEqual(
            UserAgent.make(platform: .iOS, machine: "iPod9,1", osVersion: os(15, 8)),
            "Mozilla/5.0 (iPod touch; CPU iPhone OS 15_8 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148")
    }

    func testUserAgentForUnknowniOSDeviceIsiPhone() {
        XCTAssertEqual(
            UserAgent.make(platform: .iOS, machine: "arm64", osVersion: os(18, 0)),
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148")
    }

    func testUserAgentForMac() {
        XCTAssertEqual(
            UserAgent.make(platform: .macOS, machine: "arm64", osVersion: os(15, 5)),
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_5) AppleWebKit/605.1.15 (KHTML, like Gecko)")
    }

    func testDefaultUserAgentIdentifiesTheCurrentDevice() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let userAgent = DecisionSDK.defaultUserAgent
        XCTAssertTrue(userAgent.hasPrefix("Mozilla/5.0 ("))
        XCTAssertTrue(userAgent.contains("\(version.majorVersion)_\(version.minorVersion)"))
        #if os(iOS) && !targetEnvironment(macCatalyst)
        XCTAssertTrue(userAgent.contains("iPhone") || userAgent.contains("iPad"))
        #endif
        XCTAssertEqual(makeSDK().userAgent, userAgent)
    }

    // MARK: - Requests

    func testSendsDefaultUserAgentOnDecisionRequest() {
        let exp = expectation(description: "response received")
        makeSDK().request(placement: Placements.standard(divName: "div1", adTypes: [5])) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 5)

        let request = recordedRequests(1).first
        XCTAssertEqual(request?.value(forHTTPHeaderField: "User-Agent"), DecisionSDK.defaultUserAgent)
        XCTAssertEqual(request?.value(forHTTPHeaderField: "X-Adzerk-Sdk-Version"), "adzerk-decision-sdk-ios:\(DecisionSDK.SDKVersion)")
    }

    func testSendsCustomUserAgentOnDecisionRequest() {
        let sdk = makeSDK(userAgent: customUserAgent)
        XCTAssertEqual(sdk.userAgent, customUserAgent)

        let exp = expectation(description: "response received")
        sdk.request(placement: Placements.standard(divName: "div1", adTypes: [5])) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 5)

        let request = recordedRequests(1).first
        XCTAssertEqual(request?.value(forHTTPHeaderField: "User-Agent"), customUserAgent)
        XCTAssertEqual(request?.value(forHTTPHeaderField: "X-Adzerk-Sdk-Version"), "adzerk-decision-sdk-ios:\(DecisionSDK.SDKVersion)")
    }

    func testSendsUserAgentOnPixelAndImpressionRequests() {
        let sdk = makeSDK(userAgent: customUserAgent)

        let exp = expectation(description: "pixel fired")
        sdk.firePixel(url: pixelURL) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 5)
        sdk.recordImpression(pixelURL: pixelURL)

        let requests = recordedRequests(2)
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), customUserAgent)
        }
    }

    func testSendsUserAgentOnUserDBRequest() {
        let keyStore = FakeKeyStore()
        keyStore.save(userKey: "userkey")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        let sdk = DecisionSDK(
            keyStore: keyStore,
            transport: nil,
            queue: .main,
            requestTimeout: 5,
            userAgent: nil,
            baseConfiguration: configuration)

        let exp = expectation(description: "response received")
        sdk.userDB().readUser { _ in exp.fulfill() }
        wait(for: [exp], timeout: 5)

        let request = recordedRequests(1).first
        XCTAssertEqual(request?.value(forHTTPHeaderField: "User-Agent"), DecisionSDK.defaultUserAgent)
    }

    func testEmptyCustomUserAgentUsesDefault() {
        XCTAssertEqual(makeSDK(userAgent: "  ").userAgent, DecisionSDK.defaultUserAgent)
    }

    func testCustomUserAgentKeepsOnlyPermittedHeaderCharacters() {
        XCTAssertEqual(DecisionSDK.resolve(userAgent: "Evil/1.0\r\nX-Injected: yes"), "Evil/1.0X-Injected: yes")
        XCTAssertEqual(DecisionSDK.resolve(userAgent: "Caf\u{e9} \u{1F600}/1.0"), "Caf /1.0")
        XCTAssertEqual(DecisionSDK.resolve(userAgent: "a\u{0}\u{7f}b"), "ab")
        XCTAssertEqual(DecisionSDK.resolve(userAgent: "  a\tb~ "), "a\tb~")
        XCTAssertEqual(DecisionSDK.resolve(userAgent: "\u{8363}\u{8000}"), DecisionSDK.defaultUserAgent)
        XCTAssertEqual(DecisionSDK.resolve(userAgent: nil), DecisionSDK.defaultUserAgent)
        XCTAssertEqual(makeSDK(userAgent: "MyApp/1.0\n(iPhone)").userAgent, "MyApp/1.0(iPhone)")
    }

    func testDoesNotChangeTheConfigurationOfTheCaller() {
        let configuration = URLSessionConfiguration.ephemeral
        _ = DecisionSDK(
            keyStore: FakeKeyStore(),
            transport: nil,
            queue: .main,
            requestTimeout: 5,
            userAgent: customUserAgent,
            baseConfiguration: configuration)
        XCTAssertNil(configuration.httpAdditionalHeaders?["User-Agent"])
    }

    // MARK: - Custom transport

    func testCustomTransportReceivesRequestsWithUserAgent() {
        let transport = RecordingTransport()
        let sdk = DecisionSDK(keyStore: FakeKeyStore(), transport: transport, userAgent: customUserAgent)

        let exp = expectation(description: "response received")
        sdk.request(placement: Placements.standard(divName: "div1", adTypes: [5])) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 5)
        sdk.recordImpression(pixelURL: pixelURL)

        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests.first?.httpMethod, "POST")
        // The SDK sets User-Agent on each request before it gives the request to a custom transport.
        for request in transport.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), customUserAgent)
        }
        XCTAssertEqual(sdk.userAgent, customUserAgent)
    }
}
