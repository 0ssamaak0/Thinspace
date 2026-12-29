//
//  BrowserStatus.swift
//  Thinspace
//

import Foundation
import WebKit

enum PrivateChatStatus {
    case inactive
    case requesting
    case active
    case unconfirmed
}

/// Describe only top-level navigation failures. Cancellations occur normally
/// when opening an external link, starting a download or superseding a load.
struct BrowserFailure: Equatable {
    let title: String
    let message: String
    let symbol: String
    let retryURL: URL?

    static func navigation(_ error: Error, fallback: URL?, adapter: any ProviderAdapter) -> Self? {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return nil }
        // WebKit reports a policy-driven handoff to a download as code 102.
        if nsError.code == 102, ["WebKitErrorDomain", WKError.errorDomain].contains(nsError.domain) {
            return nil
        }
        let url = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? fallback
        let offline = nsError.domain == NSURLErrorDomain &&
            [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost].contains(nsError.code)
        return Self(
            title: offline ? "Connection Lost" : "Couldn’t Load \(adapter.provider.displayName)",
            message: offline ? "Check your internet connection and try again." : nsError.localizedDescription,
            symbol: offline ? "wifi.slash" : "exclamationmark.triangle",
            retryURL: url.flatMap { $0.scheme == "https" && adapter.classify($0) == .application ? $0 : nil }
        )
    }

    static func terminated(_ url: URL?, adapter: any ProviderAdapter) -> Self {
        Self(
            title: "Page Stopped Responding",
            message: "Reload the page to continue.",
            symbol: "arrow.clockwise.circle",
            retryURL: url.flatMap { $0.scheme == "https" && adapter.classify($0) == .application ? $0 : nil }
        )
    }
}
