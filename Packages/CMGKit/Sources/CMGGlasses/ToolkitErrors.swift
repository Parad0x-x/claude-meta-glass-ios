import Foundation
import MWDATCore

/// The name of the case and the words of Meta's toolkit, for example
/// "noDeviceWithConnection: All discovered devices are powered off or disconnected".
/// Some texts say little ("Configuration error"), and Swift cannot print the case of an `@objc` enum by itself.
func toolkitErrorText(_ error: any Error) -> String {
    let name: String? = switch error {
    case let error as WearablesError:
        switch error {
        case .internalError: "internalError"
        case .alreadyConfigured: "alreadyConfigured"
        case .configurationError: "configurationError"
        case .missingInfoDictionary: "missingInfoDictionary"
        case .missingBundleIdentifier: "missingBundleIdentifier"
        case .missingAppName: "missingAppName"
        case .missingAppVersion: "missingAppVersion"
        case .missingBuildNumber: "missingBuildNumber"
        @unknown default: "WearablesError \(error.rawValue)"
        }
    case let error as RegistrationError:
        switch error {
        case .alreadyRegistered: "alreadyRegistered"
        case .configurationInvalid: "configurationInvalid"
        case .metaAINotInstalled: "metaAINotInstalled"
        case .networkUnavailable: "networkUnavailable"
        case .unknown: "unknown"
        case .unauthorized: "unauthorized"
        @unknown default: "RegistrationError \(error.rawValue)"
        }
    case let error as WearablesHandleURLError:
        switch error {
        case .registrationError: "registrationError"
        case .unregistrationError: "unregistrationError"
        @unknown default: "WearablesHandleURLError \(error.rawValue)"
        }
    case let error as PermissionError:
        switch error {
        case .noDevice: "noDevice"
        case .noDeviceWithConnection: "noDeviceWithConnection"
        case .connectionError: "connectionError"
        case .metaAINotInstalled: "metaAINotInstalled"
        case .requestInProgress: "requestInProgress"
        case .requestTimeout: "requestTimeout"
        case .internalError: "internalError"
        @unknown default: "PermissionError \(error.rawValue)"
        }
    case let error as NavigationError:
        switch error {
        case .metaAINotInstalled: "metaAINotInstalled"
        case .notRegistered: "notRegistered"
        @unknown default: "NavigationError \(error.rawValue)"
        }
    default: nil
    }
    let text = (error as? any DatError)?.description ?? error.localizedDescription
    return name.map { "\($0): \(text)" } ?? text
}
