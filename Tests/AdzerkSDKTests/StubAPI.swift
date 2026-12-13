import Foundation
import XCTest
@testable import AdzerkSDK

/// A request that `StubAPIURLProtocol` received.
struct StubRequest {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data

    var path: String {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
    }

    var query: [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
    }

    /// The body, if it is a JSON object.
    var json: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }
}

/// Answers the requests of the SDK with fixed responses, so that the tests do not use the network.
///
/// The stub answers only a request that the API would accept: the method, host and path must be those of
/// an API route, and the required parameters must be present. Any other request gets 404, 405 or 400, so
/// the SDK reports an error and the test fails. The click URL answers with a redirect that `URLSession`
/// follows unless the task delegate refuses it, as a real server does.
///
/// The stub also records each request, so that a test can check what the SDK sent. Call `reset()` in `setUp`.
final class StubAPIURLProtocol: URLProtocol {
    static let networkId = 9792
    static let host = "e-9792.adzerk.net"
    static let userKey = "ue1-e397eb5990"
    static let clickURL = "https://e-9792.adzerk.net/r?e=stub"
    /// Where the click URL redirects to. The stub answers it with 200, so a followed redirect is visible.
    static let clickTarget = URL(string: "http://adzerk.com")!

    // MARK: - Recorded requests

    private static let lock = NSLock()
    private static var recorded: [StubRequest] = []

    /// The requests received since the last `reset()`, oldest first.
    static var requests: [StubRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        recorded = []
    }

    /// The last request received with this method and path.
    static func lastRequest(_ method: String, _ path: String) -> StubRequest? {
        requests.last { $0.method == method && $0.path == path }
    }

    private static func record(_ request: StubRequest) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(request)
    }

    // MARK: - URLProtocol

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let received = StubRequest(
            method: request.httpMethod ?? "GET",
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.bodyData(of: request))
        Self.record(received)

        switch Self.answer(to: received) {
        case let .response(status, contentType, body):
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)

        case let .redirect(location):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": location.absoluteString])!
            // URLSession asks the task delegate whether to follow. If it follows, it stops this load and starts
            // one for `location`. If the delegate refuses, the task finishes with the 302 response below.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    /// `URLSession` gives the body to a `URLProtocol` as a stream.
    private static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    // MARK: - Routes

    private enum Answer {
        case response(status: Int, contentType: String, body: Data)
        case redirect(URL)

        static func json(_ object: Any) -> Answer {
            .response(status: 200, contentType: "application/json",
                      body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
        }

        static func error(_ status: Int, _ message: String) -> Answer {
            .response(status: status, contentType: "application/json",
                      body: (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data())
        }

        /// A 1x1 transparent GIF, as the pixel endpoints return.
        static let pixel = Answer.response(
            status: 200, contentType: "image/gif",
            body: Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!)
    }

    private static func answer(to request: StubRequest) -> Answer {
        if request.url.host == clickTarget.host {
            return .response(status: 200, contentType: "text/html", body: Data("<html></html>".utf8))
        }
        guard request.url.scheme == "https", request.url.host == host else {
            return .error(404, "unknown host: \(request.url.absoluteString)")
        }

        let path = request.path
        switch path {
        case Endpoint.decisionAPI.rawValue:
            guard request.method == "POST" else {
                return .error(405, "the Decision API takes POST, not \(request.method)")
            }
            return decisions(for: request)

        case "/r", "/i.gif":
            guard request.method == "GET" else {
                return .error(405, "\(path) takes GET, not \(request.method)")
            }
            guard request.query["e"] != nil else {
                return .error(400, "\(path) needs the e parameter")
            }
            return path == "/r" ? .redirect(clickTarget) : .pixel

        default:
            let userDB = "\(Endpoint.userDB.rawValue)/\(networkId)/"
            guard path.hasPrefix(userDB) else {
                return .error(404, "no route for \(request.method) \(path)")
            }
            return userDBAnswer(to: request, route: String(path.dropFirst(userDB.count)))
        }
    }

    private static func userDBAnswer(to request: StubRequest, route: String) -> Answer {
        guard let key = request.query["userKey"], !key.isEmpty else {
            return .error(400, "UserDB requests need the userKey parameter")
        }

        switch (request.method, route) {
        case ("GET", "read"):
            return .json(user(key: key))

        case ("POST", "custom"):
            guard request.headers["Content-Type"] == "application/json", request.json != nil else {
                return .error(400, "custom properties must be a JSON object sent as application/json")
            }
            return .json([:])

        case ("GET", "optOut/i.gif"):
            return .pixel

        case ("GET", "interest/i.gif"):
            guard let interest = request.query["interest"], !interest.isEmpty else {
                return .error(400, "interest/i.gif needs the interest parameter")
            }
            return .pixel

        case ("GET", _) where isRetargetingRoute(route):
            return .pixel

        default:
            return .error(404, "no UserDB route for \(request.method) \(route)")
        }
    }

    /// `rt/{advertiserId}/{segment}/i.gif`
    private static func isRetargetingRoute(_ route: String) -> Bool {
        let parts = route.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "rt" && Int(parts[1]) != nil && Int(parts[2]) != nil && parts[3] == "i.gif"
    }

    // MARK: - Decision API

    /// One decision for each placement in the request, or a list of decisions when `count` is more than 1.
    private static func decisions(for request: StubRequest) -> Answer {
        guard let json = request.json else {
            return .error(400, "the body is not a JSON object")
        }
        if let problem = problem(inDecisionRequest: json) {
            return .error(400, problem)
        }

        var decisions: [String: Any] = [:]
        for placement in json["placements"] as? [[String: Any]] ?? [] {
            guard let divName = placement["divName"] as? String else { continue }
            let count = placement["count"] as? Int ?? 1
            decisions[divName] = count > 1 ? Array(repeating: decision, count: count) : decision
        }

        let key = (json["user"] as? [String: Any])?["key"] as? String ?? userKey
        return .json(["user": ["key": key], "decisions": decisions])
    }

    /// Checks the fields that the API needs, and the type of the fields that the SDK sends.
    /// Returns a description of the first problem, or nil.
    private static func problem(inDecisionRequest json: [String: Any]) -> String? {
        guard let placements = json["placements"] as? [[String: Any]], !placements.isEmpty else {
            return "placements must be a non-empty array of objects"
        }

        var divNames = Set<String>()
        for placement in placements {
            guard let divName = placement["divName"] as? String, !divName.isEmpty else {
                return "a placement has no divName"
            }
            guard divNames.insert(divName).inserted else {
                return "two placements have the divName \(divName)"
            }
            guard placement["networkId"] is Int, placement["siteId"] is Int else {
                return "placement \(divName) needs networkId and siteId"
            }
            guard let adTypes = placement["adTypes"] as? [Int], !adTypes.isEmpty else {
                return "placement \(divName) needs adTypes"
            }
            if let count = placement["count"], ((count as? Int) ?? 0) < 1 {
                return "placement \(divName) has an invalid count"
            }
        }

        let typeChecks: [(key: String, isValid: (Any) -> Bool)] = [
            ("user", { ($0 as? [String: Any])?["key"] is String }),
            ("keywords", { $0 is [String] }),
            ("blockedCreatives", { $0 is [Int] }),
            ("flightViewTimes", { $0 is [String: [Int]] }),
            ("consent", { $0 is [String: Any] }),
            ("enableBotFiltering", { $0 is Bool }),
            ("url", { $0 is String }),
        ]
        for check in typeChecks {
            if let value = json[check.key], !check.isValid(value) {
                return "\(check.key) has the wrong type"
            }
        }
        return nil
    }

    private static let decision: [String: Any] = [
        "adId": 111,
        "creativeId": 222,
        "flightId": 333,
        "campaignId": 444,
        "advertiserId": 555,
        "priorityId": 666,
        "clickUrl": clickURL,
        "impressionUrl": "https://e-9792.adzerk.net/i.gif?e=stub",
        "contents": [[
            "type": "html",
            "template": "image",
            "data": ["imageUrl": "https://static.adzerk.net/stub.png", "height": 250, "width": 300],
            "body": "<a href=\"\(clickURL)\"><img src=\"https://static.adzerk.net/stub.png\"></a>",
        ]],
        "height": 250,
        "width": 300,
        "events": [],
    ]

    /// The user record for the key that the request sent.
    private static func user(key: String) -> [String: Any] {
        [
            "key": key,
            "blockedItems": ["advertisers": [], "campaigns": [], "creatives": [], "flights": []],
            "interests": ["Sports"],
            "custom": [:],
            "optOut": false,
        ]
    }
}

// MARK: - What the SDK sent

extension StubAPIURLProtocol {
    /// The JSON body of the last Decision API request.
    static func sentDecisionRequest(file: StaticString = #file, line: UInt = #line) throws -> [String: Any] {
        try XCTUnwrap(lastRequest("POST", Endpoint.decisionAPI.rawValue)?.json,
                      "no Decision API request was sent", file: file, line: line)
    }

    /// The first placement in the body of the last Decision API request.
    static func sentPlacement(file: StaticString = #file, line: UInt = #line) throws -> [String: Any] {
        let placements = try sentDecisionRequest(file: file, line: line)["placements"] as? [[String: Any]]
        return try XCTUnwrap(placements?.first, "the Decision API request has no placement", file: file, line: line)
    }

    /// The last UserDB request with this method and route, such as `read` or `interest/i.gif`.
    static func sentUserDBRequest(_ method: String, _ route: String,
                                  file: StaticString = #file, line: UInt = #line) throws -> StubRequest {
        try XCTUnwrap(lastRequest(method, "\(Endpoint.userDB.rawValue)/\(networkId)/\(route)"),
                      "no \(method) \(route) request was sent", file: file, line: line)
    }
}

/// Makes an SDK instance that sends its requests to `StubAPIURLProtocol`.
func makeStubbedSDK(keyStore: UserKeyStore, queue: DispatchQueue = .main) -> DecisionSDK {
    DecisionSDK(
        keyStore: keyStore,
        transport: nil,
        queue: queue,
        requestTimeout: 5,
        userAgent: nil,
        baseConfiguration: makeStubbedSessionConfiguration())
}

/// A session configuration that sends its requests to `StubAPIURLProtocol`.
func makeStubbedSessionConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubAPIURLProtocol.self]
    return configuration
}
