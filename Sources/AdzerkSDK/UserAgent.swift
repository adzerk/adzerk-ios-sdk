import Foundation

/// Builds the default `User-Agent` header value, which identifies the device and the OS version.
///
/// The value has the same shape as the User-Agent of a web view on the device, for example
/// `Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148`.
/// It is built from the hardware identifier and `ProcessInfo`, so it needs no UIKit or WebKit call
/// and is safe to build on any thread.
enum UserAgent {
    enum Platform {
        case iOS
        case macOS
        case tvOS
        case watchOS
        case other

        static var current: Platform {
            #if targetEnvironment(macCatalyst)
            return .macOS
            #elseif os(iOS)
            return .iOS
            #elseif os(macOS)
            return .macOS
            #elseif os(tvOS)
            return .tvOS
            #elseif os(watchOS)
            return .watchOS
            #else
            return .other
            #endif
        }
    }

    // Web views on Apple platforms report these two tokens with the same value on every OS version.
    private static let webKit = "AppleWebKit/605.1.15 (KHTML, like Gecko)"
    private static let mobile = "Mobile/15E148"

    /// The User-Agent for the device that the app runs on.
    static let current: String = make(
        platform: .current,
        machine: machineIdentifier(),
        osVersion: ProcessInfo.processInfo.operatingSystemVersion
    )

    /// Builds a User-Agent.
    /// - Parameters:
    ///   - platform: the platform that the SDK was built for
    ///   - machine: the hardware identifier, such as `iPhone15,2` or `iPad13,1`
    ///   - osVersion: the OS version
    static func make(platform: Platform, machine: String, osVersion: OperatingSystemVersion) -> String {
        var version = "\(osVersion.majorVersion)_\(osVersion.minorVersion)"
        if osVersion.patchVersion > 0 {
            version += "_\(osVersion.patchVersion)"
        }

        switch platform {
        case .iOS:
            if machine.hasPrefix("iPad") {
                return "Mozilla/5.0 (iPad; CPU OS \(version) like Mac OS X) \(webKit) \(mobile)"
            }
            let device = machine.hasPrefix("iPod") ? "iPod touch" : "iPhone"
            return "Mozilla/5.0 (\(device); CPU iPhone OS \(version) like Mac OS X) \(webKit) \(mobile)"
        case .macOS:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X \(version)) \(webKit)"
        case .tvOS:
            return "Mozilla/5.0 (Apple TV; CPU OS \(version) like Mac OS X) \(webKit)"
        case .watchOS:
            return "Mozilla/5.0 (Apple Watch; CPU OS \(version) like Mac OS X) \(webKit)"
        case .other:
            return "Mozilla/5.0 (Apple; CPU OS \(version) like Mac OS X) \(webKit)"
        }
    }

    /// The hardware identifier of the device, such as `iPhone15,2`. In the simulator this is the
    /// identifier of the simulated device.
    static func machineIdentifier() -> String {
        #if targetEnvironment(simulator)
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        #endif

        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        return mirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(bitPattern: value)))
        }
    }
}
