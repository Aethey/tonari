import Foundation

struct ConnectionPreferences {
    private let defaults: UserDefaults
    private let reconnectKey = "tonari.automaticallyReconnects"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var automaticallyReconnects: Bool {
        get { defaults.object(forKey: reconnectKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: reconnectKey) }
    }
}
