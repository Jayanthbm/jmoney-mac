import Foundation
import Observation

/// Persists the Privacy Mode (hide/mask amounts) toggle across launches.
@Observable
final class PrivacyStore {
    private static let key = "privacy_mode_enabled"
    private let defaults: UserDefaults

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.key)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isEnabled = defaults.bool(forKey: Self.key)
    }

    func toggle() {
        isEnabled.toggle()
    }

    func mask(_ formatted: String) -> String {
        isEnabled ? "₹••••" : formatted
    }
}
