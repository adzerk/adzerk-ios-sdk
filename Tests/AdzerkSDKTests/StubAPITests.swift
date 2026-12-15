import XCTest
@testable import AdzerkSDK

/// Checks that `StubAPIURLProtocol` rejects the requests that the API rejects. The SDK tests can only
/// fail on a wrong request if the stub does not answer it with success.
final class StubAPITests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        StubAPIURLProtocol.reset()
        session = URLSession(configuration: makeStubbedSessionConfiguration())
    }

    override func tearDown() {
        session.invalidateAndCancel()
        session = nil
        super.tearDown()
    }

    func testRejectsUnknownUserDBRoute() throws {
        let response = try send("GET", "https://e-9792.adzerk.net/udb/9792/customs?userKey=k")
        XCTAssertEqual(response.statusCode, 404)
    }

    func testRejectsUserDBRequestWithoutUserKey() throws {
        let response = try send("GET", "https://e-9792.adzerk.net/udb/9792/read")
        XCTAssertEqual(response.statusCode, 400)
    }

    func testRejectsUserDBRequestWithWrongMethod() throws {
        let response = try send("GET", "https://e-9792.adzerk.net/udb/9792/custom?userKey=k")
        XCTAssertEqual(response.statusCode, 404)
    }

    func testRejectsDecisionRequestWithWrongMethod() throws {
        let response = try send("GET", "https://e-9792.adzerk.net/api/v2")
        XCTAssertEqual(response.statusCode, 405)
    }

    func testRejectsDecisionRequestWithoutAdTypes() throws {
        let body = #"{"placements": [{"divName": "div1", "networkId": 9792, "siteId": 306998, "adTypes": []}]}"#
        let response = try send("POST", "https://e-9792.adzerk.net/api/v2", body: body)
        XCTAssertEqual(response.statusCode, 400)
    }

    func testRejectsDecisionRequestWithWrongOptionType() throws {
        let body = #"{"placements": [{"divName": "div1", "networkId": 9792, "siteId": 306998, "adTypes": [5]}], "keywords": "cheese"}"#
        let response = try send("POST", "https://e-9792.adzerk.net/api/v2", body: body)
        XCTAssertEqual(response.statusCode, 400)
    }

    /// `testSimpleFirePixel` expects a 302. This shows that the 302 comes from `NoRedirectSessionDelegate`
    /// and not from the stub: without that delegate, `URLSession` follows the redirect.
    func testClickRedirectIsFollowedWithoutNoRedirectDelegate() throws {
        let response = try send("GET", StubAPIURLProtocol.clickURL)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.url, StubAPIURLProtocol.clickTarget)
    }

    private func send(_ method: String, _ url: String, body: String? = nil,
                      file: StaticString = #file, line: UInt = #line) throws -> HTTPURLResponse {
        var request = URLRequest(url: try XCTUnwrap(URL(string: url), file: file, line: line))
        request.httpMethod = method
        request.httpBody = body.map { Data($0.utf8) }

        let done = expectation(description: "\(method) \(url)")
        var result: HTTPURLResponse?
        session.dataTask(with: request) { _, response, error in
            XCTAssertNil(error, file: file, line: line)
            result = response as? HTTPURLResponse
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
        return try XCTUnwrap(result, "no HTTP response", file: file, line: line)
    }
}
