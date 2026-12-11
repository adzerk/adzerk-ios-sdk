import Foundation

/// Represents the interface for making requests against the Adzerk Decision API
public class DecisionSDK {
    
    public static var SDKVersion = AdzerkDecisionSDKVersionString
    
    /** Provides storage for the default network ID to be used with all placement requests. If a value is present here,
    each placement request does not need to provide it.  Any value in the placement request will override this value.
    Useful for the common case where the network ID is constant for your application. */
    public static var defaultNetworkId: Int?
    
    /** Provides storage for the default site ID to be used with all placement requests. If a value is present here,
    each placement request does not need to provide it.  Any value in the placement request will override this value.
    Useful for the common case where the network ID is constant for your application.
    */
    public static var defaultSiteId: Int?
    
    public static var logger = Logger()
    
    /** The `User-Agent` header value that the SDK sends when no custom value is passed to `init`.
     It identifies the device and the OS version, in the same shape as the User-Agent of a web view on the device.
     For example: `Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148`
     */
    public static let defaultUserAgent: String = UserAgent.current
    
    /** The base URL template to use for API requests. {subdomain} must be replaced in this template string before use. */
    private static let AdzerkHostnameTemplate = "{subdomain}.adzerk.net"
    
    private static var _hostOverride: String?
    
    /** The host to use for outgoing API requests. If not set, a default Adzerk hostname will be
     used that is based on the default network ID. This must be set prior to making requests.
     
     Failing to set defaultNetworkID or host explicitly will result in a `fatalError`.
     
     Note that the defaultNetworkID-based subdomain will not change if a different networkID is
     supplied for a specific request.
     */
    public static var host: String {
        get {
            if let hostOverride = _hostOverride {
                return hostOverride
            }
            
            guard let networkId = defaultNetworkId else {
                fatalError("You must set the defaultNetworkId or set a specific subdomain on `AdzerkSDK`")
            }
            let subdomain = "e-\(networkId)"
            return AdzerkHostnameTemplate.replacingOccurrences(of: "{subdomain}", with: subdomain)
        }
        set { _hostOverride = newValue }
    }
    
    private let keyStore: UserKeyStore
    private let transport: Transport
    private let session: URLSession
    private let queue: DispatchQueue
    private let requestTimeout: TimeInterval
    private let decoder = AdzerkJSONDecoder()
    private let sessionConfiguration: URLSessionConfiguration
    
    /** The `User-Agent` header value that this instance sends with each request. The SDK sets it on each
     request, so a custom `Transport` receives requests that already have it.
     */
    public let userAgent: String
    
    /** Returns the header value to send for a custom value. `URLSession` drops a header value that has a line
     break and does not send non-ASCII characters correctly, so only tab and printable ASCII characters are kept.
     A nil value, or a value that is empty after this, selects the default.
     */
    static func resolve(userAgent: String?) -> String {
        guard let userAgent = userAgent else {
            return defaultUserAgent
        }
        let permitted = userAgent.unicodeScalars.filter { $0.value == 0x09 || (0x20...0x7e).contains($0.value) }
        let custom = String(String.UnicodeScalarView(permitted)).trimmingCharacters(in: .whitespaces)
        if custom.isEmpty {
            return defaultUserAgent
        }
        if custom != userAgent {
            logger.log(.warning, message: "The custom User-Agent has characters that are not permitted in a header value. They were removed.")
        }
        return custom
    }
    
    /** Initializes a new instance of `AdzerkSDK`
     Parameters:
     - keyStore: The object that will store user keys. Defaults to a Keychain-based store.
     - transport: The object that sends requests. Defaults to a `URLSession`-based transport. The SDK sets
       `User-Agent` on each request before it gives the request to the transport. The `firePixel` requests do
       not go through the transport and have the same `User-Agent`.
     - queue: The queue that all callbacks will be dispatched on. Defaults to `DispatchQueue.main`.
     - userAgent: The `User-Agent` header value to send with each request. Defaults to `DecisionSDK.defaultUserAgent`,
       which identifies the device and the OS version. Characters that are not permitted in a header value
       (control and non-ASCII characters) are removed.
     */
    public convenience init(
        keyStore: UserKeyStore = UserKeyStoreKeychain(),
        transport: Transport? = nil,
        queue: DispatchQueue = .main,
        requestTimeout: TimeInterval = 30,
        userAgent: String? = nil
    ) {
        self.init(
            keyStore: keyStore,
            transport: transport,
            queue: queue,
            requestTimeout: requestTimeout,
            userAgent: userAgent,
            baseConfiguration: .default)
    }
    
    /// Lets tests supply the base session configuration, for example to add a stub `URLProtocol`.
    init(
        keyStore: UserKeyStore,
        transport: Transport?,
        queue: DispatchQueue,
        requestTimeout: TimeInterval,
        userAgent: String?,
        baseConfiguration: URLSessionConfiguration
    ) {
        let userAgent = Self.resolve(userAgent: userAgent)
        self.userAgent = userAgent
        
        // Use a copy, so that the configuration of the caller does not change.
        let configuration = (baseConfiguration.copy() as? URLSessionConfiguration) ?? baseConfiguration
        var headers = configuration.httpAdditionalHeaders ?? [:]
        headers["X-Adzerk-Sdk-Version"] = "adzerk-decision-sdk-ios:\(Self.SDKVersion)"
        headers["User-Agent"] = userAgent
        configuration.httpAdditionalHeaders = headers
        self.sessionConfiguration = configuration
        
        self.keyStore = keyStore
        self.queue = queue
        let session = URLSession(configuration: configuration)
        self.session = session
        self.requestTimeout = requestTimeout
        self.transport = UserAgentTransport(
            base: transport ?? NetworkTransport(session: session, logger: Self.logger, callbackQueue: queue),
            userAgent: userAgent)
    }
    
    public func request<P: Placement>(placement: P, options: PlacementRequest<P>.Options? = nil, completion: @escaping (Result<PlacementResponse, AdzerkError>) -> Void) {
        request(placements: [placement], options: options, completion: completion)
    }
    
    public func request<P: Placement>(placements: [P], options: PlacementRequest<P>.Options? = nil, completion: @escaping (Result<PlacementResponse, AdzerkError>) -> Void) {
        do {
            let url = Endpoint.decisionAPI.baseURL()
            var req = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: requestTimeout)
            req.httpMethod = "POST"
            req.httpBody = try PlacementRequest(placements: placements, options: options, userKeyStore: keyStore).encodeBody()
            
            transport.send(req,
                           decode: { data in
                                let response = try self.decoder.decode(PlacementResponse.self, from: data)
                                
                                // intercept response and set the user key
                                if let key = response.user?.key {
                                    self.keyStore.save(userKey: key)
                                }
                            
                                return response
                           },
                           completion: completion)
        } catch {
            queue.async {
                completion(.failure(.errorPreparingRequest(nil)))
            }
        }
    }
    
    /// Records an impression from a decision impression URL. This is a fire and forget request
    public func recordImpression(pixelURL: URL) {
        let request = URLRequest(url: pixelURL)
        transport.send(request) { result in
            if case .failure(let error) = result {
                Self.logger.log(.error, message: "Error recording impression for \(pixelURL): \(error)")
            }
        }
    }
    
    public func firePixel(
        url: URL,
        override: Double? = nil,
        additional: Double? = nil,
        grossMerchandiseValue: Double? = nil,
        completion complete: @escaping (Result<FirePixelResponse, AdzerkError>) -> Void
    ) {
        let callbackQueue: DispatchQueue = .main

        var url = url
        if let override = override {
            url = url.appendingQueryParameters(["override": String(override)])
        }
        if let additional = additional {
            url = url.appendingQueryParameters(["additional": String(additional)])
        }
        if let grossMerchandiseValue = grossMerchandiseValue {
            url = url.appendingQueryParameters(["gmv": String(grossMerchandiseValue)])
        }
        let urlRequest = URLRequest(url: url)
        let sessionDelegate = NoRedirectSessionDelegate()
        let session = URLSession(configuration: sessionConfiguration, delegate: sessionDelegate, delegateQueue: nil)
        let task = session.dataTask(with: urlRequest) { (data, response, error) in
            if let error = error {
                callbackQueue.async {
                    complete(.failure(.networkingError(error)))
                }
                return
            }

            guard let http = response as? HTTPURLResponse else {
                callbackQueue.async {
                    complete(.failure(.invalidResponse))
                }
                return
            }

            let statusCode = http.statusCode
            let location = http.allHeaderFields["Location"] as? String
            let firePixelResponse = FirePixelResponse(statusCode: statusCode, location: location)

            callbackQueue.async {
                complete(.success(firePixelResponse))
            }
        }

        task.resume()
    }
    
    public func userDB(networkId: Int? = nil) -> UserDB {
        guard let networkId = networkId ?? DecisionSDK.defaultNetworkId else {
            fatalError("You must provide a networkId or set the defaultNetworkId on `AdzerkSDK`")
        }
        return UserDB(
            host: DecisionSDK.host,
            networkId: networkId,
            keyStore: keyStore,
            logger: Self.logger,
            transport: transport)
    }
}

#if swift(>=5.5)

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
@MainActor
extension DecisionSDK {
    public func request<P: Placement>(placement: P, options: PlacementRequest<P>.Options? = nil) async -> Result<PlacementResponse, AdzerkError> {
        return await request(placements: [placement], options: options)
    }
    
    public func request<P: Placement>(placements: [P], options: PlacementRequest<P>.Options? = nil) async -> Result<PlacementResponse, AdzerkError> {
        do {
            let url = Endpoint.decisionAPI.baseURL()
            var req = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: requestTimeout)
            req.httpMethod = "POST"
            req.httpBody = try PlacementRequest(placements: placements, options: options, userKeyStore: keyStore).encodeBody()
            
            return await transport.send(req, decode: { data in
                let response = try self.decoder.decode(PlacementResponse.self, from: data)
                
                // intercept response and set the user key
                if let key = response.user?.key {
                    self.keyStore.save(userKey: key)
                }
            
                return response
            })
        } catch {
            return .failure(.errorPreparingRequest(nil))
        }
    }
    
    public func firePixel(url: URL) async -> Result<FirePixelResponse, AdzerkError> {
        return await firePixel(url: url, override: nil, additional: nil)
    }

    public func firePixel(url: URL, override: Double) async -> Result<FirePixelResponse, AdzerkError> {
        return await firePixel(url: url, override: override, additional: nil)
    }

    public func firePixel(url: URL, additional: Double) async -> Result<FirePixelResponse, AdzerkError> {
        return await firePixel(url: url, override: nil, additional: additional)
    }

    private func firePixel(url: URL, override: Double?, additional: Double?) async -> Result<FirePixelResponse, AdzerkError> {
        var url = url
        if let override = override {
            url = url.appendingQueryParameters(["override": String(override)])
        }
        if let additional = additional {
            url = url.appendingQueryParameters(["additional": String(additional)])
        }
        let urlRequest = URLRequest(url: url)
        let sessionDelegate = NoRedirectSessionDelegate()
        let session = URLSession(configuration: sessionConfiguration, delegate: sessionDelegate, delegateQueue: nil)
        do {
            let (_, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                return .failure(.invalidResponse)
            }
            let statusCode = http.statusCode
            let location = http.allHeaderFields["Location"] as? String
            let firePixelResponse = FirePixelResponse(statusCode: statusCode, location: location)
            return .success(firePixelResponse)
        } catch let err {
            return .failure(.networkingError(err))
        }
    }
}

#endif

/// Sets the `User-Agent` header on each request, then gives the request to the wrapped transport.
/// This keeps one source for the value, for the default transport and for a custom one.
struct UserAgentTransport: Transport {
    let base: Transport
    let userAgent: String

    var timeout: TimeInterval { base.timeout }
    var callbackQueue: DispatchQueue { base.callbackQueue }

    private func prepare(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    func send(_ request: URLRequest, completion: @escaping (Result<Data, AdzerkError>) -> Void) {
        base.send(prepare(request), completion: completion)
    }

    func send<T>(_ request: URLRequest, decode: @escaping (Data) throws -> T, completion: @escaping (Result<T, AdzerkError>) -> Void) {
        base.send(prepare(request), decode: decode, completion: completion)
    }

    #if swift(>=5.5)

    @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
    func send(_ request: URLRequest) async -> Result<Data, AdzerkError> {
        await base.send(prepare(request))
    }

    @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
    func send<T>(_ request: URLRequest, decode: @escaping (Data) throws -> T) async -> Result<T, AdzerkError> {
        await base.send(prepare(request), decode: decode)
    }

    #endif
}
