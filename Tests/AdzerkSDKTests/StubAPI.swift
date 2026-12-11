import Foundation
@testable import AdzerkSDK

/// Answers the requests of the SDK with fixed responses, so that the tests do not use the network.
final class StubAPIURLProtocol: URLProtocol {
    static let userKey = "ue1-e397eb5990"
    static let clickURL = "https://e-9792.adzerk.net/r?e=stub"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        var status = 200
        var headers = ["Content-Type": "application/json"]
        var body = Data("{}".utf8)

        if url.path.hasPrefix("/api/v2") {
            body = Self.decisionResponse(forRequestBody: Self.bodyData(of: request))
        } else if url.path.hasSuffix("/read") {
            body = Data(Self.userJSON.utf8)
        } else if url.path == "/r" {
            // The click URL answers with a redirect. A response from a URLProtocol is not followed.
            status = 302
            headers = ["Location": "http://adzerk.com"]
            body = Data()
        }

        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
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

    /// One decision for each placement in the request, or a list of decisions when `count` is more than 1.
    private static func decisionResponse(forRequestBody body: Data) -> Data {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let placements = json?["placements"] as? [[String: Any]] ?? []

        var decisions: [String: Any] = [:]
        for placement in placements {
            guard let divName = placement["divName"] as? String else { continue }
            let count = placement["count"] as? Int ?? 1
            decisions[divName] = count > 1 ? (0..<count).map { _ in decision } : decision
        }

        let response: [String: Any] = ["user": ["key": userKey], "decisions": decisions]
        return (try? JSONSerialization.data(withJSONObject: response)) ?? Data("{}".utf8)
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

    private static let userJSON = """
    {
      "key": "\(userKey)",
      "blockedItems": {"advertisers": [], "campaigns": [], "creatives": [], "flights": []},
      "interests": ["Sports"],
      "custom": {},
      "optOut": false
    }
    """
}

/// Makes an SDK instance that sends its requests to `StubAPIURLProtocol`.
func makeStubbedSDK(keyStore: UserKeyStore, queue: DispatchQueue = .main) -> DecisionSDK {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubAPIURLProtocol.self]
    return DecisionSDK(
        keyStore: keyStore,
        transport: nil,
        queue: queue,
        requestTimeout: 5,
        userAgent: nil,
        baseConfiguration: configuration)
}
