import Foundation
import Combine

/// License manager stub — bstats is free forever.
/// All license checks return true. No network calls are made.
final class LicenseManager: ObservableObject {
    static let shared = LicenseManager()

    /// Always licensed — no trial, no expiration.
    @Published var isLicensed: Bool = true
    @Published var isInTrial: Bool = false
    @Published var trialDaysRemaining: Int = 0

    private init() {}

    func refreshIfNeeded() {
        // No-op: always licensed
    }

    func revalidate() {
        // No-op: always licensed
    }

    func activate(sessionId: String) {
        // No-op: already activated
    }

    func startCheckout() {
        // No-op: free forever
    }
}
