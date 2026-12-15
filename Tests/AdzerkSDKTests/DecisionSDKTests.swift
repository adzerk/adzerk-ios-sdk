import XCTest
@testable import AdzerkSDK

final class DecisionSDKTests: XCTestCase {
    private let networkId = 9792
    private let siteId = 306998
    private var sdk: DecisionSDK!
    private var fakeKeyStore: UserKeyStore!
    
    override func setUp() {
        super.setUp()
        
        DecisionSDK.defaultNetworkId = networkId
        DecisionSDK.defaultSiteId = siteId
        DecisionSDK.logger.level = .debug
        fakeKeyStore = FakeKeyStore()
        StubAPIURLProtocol.reset()
        sdk = makeStubbedSDK(keyStore: fakeKeyStore)
    }

    func testDefaultNetworkId() {
        XCTAssertEqual(9792, DecisionSDK.defaultNetworkId)
    }
    
    func testDefaultSiteId() {
        XCTAssertEqual(306998, DecisionSDK.defaultSiteId)
    }
    
    func testCallsBackOnMainQueue() {
        let expectationResult = expectation(description: "API response received")
        sdk.request(placement: Placements.standard(divName: "div1", adTypes: [5])) { response in
            XCTAssert(Thread.isMainThread, "Called back on background thread")
            expectationResult.fulfill()
        }
        waitForExpectations(timeout: 3.0, handler: nil)
    }
    
    func testCallsBackOnProvidedQueue() {
        // Not a .background queue: on a busy CI machine, its work can wait for seconds and the test times out.
        let myQueue = DispatchQueue(label: "DecisionSDKTests.callbackQueue")
        let myQueueKey = DispatchSpecificKey<Void>()
        myQueue.setSpecific(key: myQueueKey, value: ())
        let sdkWithQueue = makeStubbedSDK(keyStore: fakeKeyStore, queue: myQueue)
        let expectation = self.expectation(description: "API response received")
        sdkWithQueue.request(placement: Placements.standard(divName: "div1", adTypes: [5])) { response in
            XCTAssertNotNil(DispatchQueue.getSpecific(key: myQueueKey), "Did not call back on the provided queue")
            expectation.fulfill()
        }
        waitForExpectations(timeout: 3.0, handler: nil)
    }
    
    func testCanRequestSimplePlacement() {
        let expectationResult = expectation(description: "API response received")
        sdk.request(placement: Placements.standard(divName: "div1", adTypes: [5]), completion: completionCheckingSuccessfulResponse(expectation: expectationResult))
        waitForExpectations(timeout: 3.0, handler: nil)
    }
    
    func testCanRequestCustomPlacementWithCustomProperties() throws {
        let placement = Placements.custom(divName: "div1", adTypes: [5])
        placement.flightId = 699801
        placement.zoneIds = [136961]
        placement.properties = [
            "custom_key": .string("custom_value"),
            "foos": .array([.string("bar"), .string("baz"), .string("quux")]),
            "minions": .dictionary([
                "stuart": .int(12),
                "kevin": .int(13),
                "bob": .int(18)
            ])
        ]
        
        let expectation = self.expectation(description: "API response received")
        sdk.request(placement: placement, completion: completionExtractingSuccessfulValue(expectation: expectation) { response in
            if let dec = response.decisions["div1"]?.first {
                XCTAssertTrue(dec.adId != nil, "Ad id was not set")
                XCTAssertTrue(dec.creativeId != nil, "Creative id was not set")
                XCTAssertTrue(dec.flightId != nil, "Flight id was not set")
                XCTAssertTrue(dec.campaignId != nil, "Campaign id was not set")
                XCTAssertTrue(dec.advertiserId != nil, "Advertiser id was not set")
                XCTAssertTrue(dec.clickUrl != nil, "Click URL was not set")
                
                XCTAssertEqual(dec.contents.count, 1, "Should have had 1 item in contents")
                do {
                    let content = try XCTUnwrap(dec.contents.first)
                    XCTAssertEqual(content.type, .html, "content type should be html")
                    
                    XCTAssertEqual(content.template, "image", "content template should be image")
                    XCTAssertNotNil(content.data, "content data should have been set")
                    XCTAssertNotNil(content.body, "content body should have been set")
                    XCTAssertEqual(dec.events.count, 0, "events should have been an empty array")
                } catch {
                    XCTFail(error.localizedDescription)
                }
                
            } else {
                XCTFail("couldn't find div1 in response")
            }
        })
        
        waitForExpectations(timeout: 3.0, handler: nil)
        
        let sent = try StubAPIURLProtocol.sentPlacement()
        XCTAssertEqual(sent["flightId"] as? Int, 699801)
        XCTAssertEqual(sent["zoneIds"] as? [Int], [136961])
        let properties = try XCTUnwrap(sent["properties"] as? [String: Any])
        XCTAssertEqual(properties["custom_key"] as? String, "custom_value")
        XCTAssertEqual(properties["foos"] as? [String], ["bar", "baz", "quux"])
        XCTAssertEqual(properties["minions"] as? [String: Int], ["stuart": 12, "kevin": 13, "bob": 18])
    }
    
    func testRequestMultiplePlacementsReturnsDecisionsForEach() {
        let placement1 = Placements.standard(divName: "div1", adTypes: [5])
        let placement2 = Placements.standard(divName: "div2", adTypes: [5])
        let exp = expectation(description: "API Response Received")
        sdk.request(placements: [placement1, placement2]) { result in
            exp.fulfill()
            do {
                let response = try result.get()
                XCTAssertNotNil(response.decisions["div1"])
                XCTAssertNotNil(response.decisions["div2"])
            } catch {
                XCTFail(error.localizedDescription)
            }
        }
        waitForExpectations(timeout: 5, handler: nil)
    }
    
    func testRequestPlacementsWithOptions() throws {
        let placement = Placements.custom(divName: "div1", adTypes: [5])
        placement.adId = 1
        placement.campaignId = 1
        placement.flightId = 1
        placement.eventIds = [123]
        placement.properties = ["key": .string("val")]
        
        var options = placement.options()
        options.flightViewTimes = ["1234": [1512512, 1241212]]
        options.consent = .init(gdpr: true)
        options.blockedCreatives = [1,2,3]
        options.keywords = ["cheese", "apples", "wine"]
        
        let exp = expectation(description: "API response received")
        sdk.request(placement: placement, options: options, completion: completionExtractingSuccessfulValue(expectation: exp, validationHandler: { response in
            XCTAssertNotNil(response.decisions["div1"])
        }))
        
        waitForExpectations(timeout: 5, handler: nil)
        
        let body = try StubAPIURLProtocol.sentDecisionRequest()
        XCTAssertEqual(body["keywords"] as? [String], ["cheese", "apples", "wine"])
        XCTAssertEqual(body["blockedCreatives"] as? [Int], [1, 2, 3])
        XCTAssertEqual(body["flightViewTimes"] as? [String: [Int]], ["1234": [1512512, 1241212]])
        XCTAssertEqual((body["consent"] as? [String: Any])?["gdpr"] as? Bool, true)
        let sent = try StubAPIURLProtocol.sentPlacement()
        XCTAssertEqual(sent["adId"] as? Int, 1)
        XCTAssertEqual(sent["campaignId"] as? Int, 1)
        XCTAssertEqual(sent["flightId"] as? Int, 1)
        XCTAssertEqual(sent["eventIds"] as? [Int], [123])
        XCTAssertEqual((sent["properties"] as? [String: Any])?["key"] as? String, "val")
    }
    
    func testCanReadUser() {
        let userKey = "ue1-e397eb5990"
        fakeKeyStore.save(userKey: userKey)
        let exp = expectation(description: "API Response Received")
        sdk.userDB().readUser() { result in
            exp.fulfill()
            if let user = result.getOrFail() {
                XCTAssertEqual(user.key, "ue1-e397eb5990")
                XCTAssert(user.interests.contains("Sports"))
                XCTAssertEqual(user.blockedItems, [
                    "advertisers": .array([]),
                    "campaigns": .array([]),
                    "creatives": .array([]),
                    "flights": .array([]),
                ]
                )
            }
        }
        waitForExpectations(timeout: 5, handler: nil)
    }
    
    func testCanPostUserProperties() throws {
        let userKey = "ue1-e397eb5990"
        fakeKeyStore.save(userKey: userKey)
        let exp = expectation(description: "API Response Received")
        sdk.userDB().postProperties([
            "favoriteFoods": .array([
                .string("apple"),
                .string("banana")
            ])
        ]) { result in
            exp.fulfill()
            result.getOrFail()
        }
        waitForExpectations(timeout: 5, handler: nil)
        
        let sent = try StubAPIURLProtocol.sentUserDBRequest("POST", "custom")
        XCTAssertEqual(sent.query["userKey"], userKey)
        XCTAssertEqual(sent.json?["favoriteFoods"] as? [String], ["apple", "banana"])
    }
    
    func testCanOptOut() throws {
        let userKey = UUID().uuidString
        fakeKeyStore.save(userKey: userKey)
        let exp = expectation(description: "API Response Received")
        sdk.userDB().optOut { result in
            exp.fulfill()
            result.getOrFail()
        }
        waitForExpectations(timeout: 5, handler: nil)
        
        XCTAssertEqual(try StubAPIURLProtocol.sentUserDBRequest("GET", "optOut/i.gif").query["userKey"], userKey)
    }
    
    func testSavesUserKeyOnPlacementRequest() {
        let fakeKeyStore = FakeKeyStore()
        let sdk = makeStubbedSDK(keyStore: fakeKeyStore)
        let exp = expectation(description: "API response received")
        let placement = Placements.standard(divName: "div1", adTypes: [5])
        sdk.request(placement: placement) { result in
            exp.fulfill()
            XCTAssertTrue(fakeKeyStore.currentUserKey != nil, "User key was not set")
        }
        waitForExpectations(timeout: 3.0, handler: nil)
    }
    
    func testMultiWinnerRequest() {
        let mwPlacement = Placements.standard(divName: "div1", adTypes: [5], count: 3)
        let exp = expectation(description: "API Response Received")
        sdk.request(placement: mwPlacement) { result in
            exp.fulfill()
            if let r = result.getOrFail() {
                let decisions = r.decisions["div1"]!
                XCTAssertGreaterThanOrEqual(decisions.count, 1)
            }
        }
        waitForExpectations(timeout: 3.0, handler: nil)
    }
    
    func testCanAddUserInterest() throws {
        let userKey = "ue1-e397eb5990"
        fakeKeyStore.save(userKey: userKey)
        
        let exp = expectation(description: "API response received")
        sdk.userDB().addInterest("cats") { result in
            exp.fulfill()
            result.getOrFail()
        }
        waitForExpectations(timeout: 5, handler: nil)
        
        let sent = try StubAPIURLProtocol.sentUserDBRequest("GET", "interest/i.gif")
        XCTAssertEqual(sent.query["interest"], "cats")
        XCTAssertEqual(sent.query["userKey"], userKey)
    }
    
    func testCanRetargetUser() throws {
        let userKey = "ue1-e397eb5990"
        fakeKeyStore.save(userKey: userKey)
        
        let exp = expectation(description: "API response received")
        sdk.userDB().retargetUser(advertiserId: 1, segment: 1) { result in
            exp.fulfill()
            result.getOrFail()
        }
        waitForExpectations(timeout: 5, handler: nil)
        
        XCTAssertEqual(try StubAPIURLProtocol.sentUserDBRequest("GET", "rt/1/1/i.gif").query["userKey"], userKey)
    }
    
    func testSimpleFirePixel() throws {
        let placement = Placements.standard(divName: "div1", adTypes: [4, 5], count: 3)
        let exp = expectation(description: "API Response Received")
        sdk.request(placement: placement) { [unowned self] result in
            if let r = result.getOrFail() {
                let decisions = r.decisions["div1"]!
                XCTAssertGreaterThanOrEqual(decisions.count, 1)
                let firstDecision = decisions[0]
                if let clickUrl = firstDecision.clickUrl {
                    self.sdk.firePixel(url: clickUrl, additional: 1.25) { result in
                        if let r = result.getOrFail() {
                            XCTAssertEqual(r.statusCode, 302)
                            XCTAssertEqual(r.location, "http://adzerk.com")
                            exp.fulfill()
                        }
                    }
                }
            }
        }
        waitForExpectations(timeout: 30.0, handler: nil)
        
        // The 302 shows that the SDK did not follow the redirect. See StubAPITests.
        let sent = try XCTUnwrap(StubAPIURLProtocol.lastRequest("GET", "/r"))
        XCTAssertEqual(sent.query["additional"], "1.25")
        XCTAssertNil(StubAPIURLProtocol.requests.first { $0.url.host == StubAPIURLProtocol.clickTarget.host })
    }

    // Assert that the API response is called and returns .Success
    // response data is ignored
    func completionCheckingSuccessfulResponse(expectation: XCTestExpectation) -> (Result<PlacementResponse, AdzerkError>) -> () {
        completionExtractingSuccessfulValue(expectation: expectation) { r in
            print(r)
        }
    }
    
    // Assert that the API response is called. Calls the validationHandler in the case of .success for callers to
    // validate the response structure.
    func completionExtractingSuccessfulValue(expectation: XCTestExpectation, validationHandler: ((PlacementResponse) -> Void)? = nil) -> (Result<PlacementResponse, AdzerkError>) -> Void {
        return { result in
            switch result {
            case .success(let placementResponse):
                validationHandler?(placementResponse)
            case .failure(let error):
                XCTFail(error.localizedDescription)
            }
            expectation.fulfill()
        }
    }
}

extension Result {
    func getOrFail(message: String? = nil, file: StaticString = #file, line: UInt = #line) -> Success? {
        do {
            return try get()
        } catch {
            XCTFail(message ?? "Result was not successful: \(error)", file: file, line: line)
            return nil
        }
    }
}
