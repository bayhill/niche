import Foundation
import Observation
import SwiftUI
import os

/// A typed setting. Declare keys as static constants next to the module that owns them,
/// named `"<moduleID>.<name>"`, e.g. `SettingsKey("convert.quality", default: 80)`.
public struct SettingsKey<Value: Codable & Sendable>: Sendable {
    public let name: String
    public let defaultValue: Value
    public init(_ name: String, default defaultValue: Value) { self.name = name; self.defaultValue = defaultValue }
}

/// Persistent, observable key-value settings (JSON in `UserDefaults`).
/// Reading through `get` inside a SwiftUI body or `withObservationTracking` subscribes to changes.
@MainActor
@Observable
public final class SettingsStore {
    /// Where the JSON for each key lives.
    private enum Storage {
        case defaults(UserDefaults)
        /// Process memory only: nothing on disk and nothing registered with `cfprefsd`.
        case memory
    }

    @ObservationIgnored private let storage: Storage
    @ObservationIgnored private var memory: [String: Data] = [:]
    @ObservationIgnored private let encoder = JSONEncoder()
    @ObservationIgnored private let decoder = JSONDecoder()
    /// Keys whose stored value could not be read, each logged once until it is written again.
    @ObservationIgnored private(set) var unreadable: Set<String> = []
    @ObservationIgnored private let log = Log.logger("settings")
    private var revision = 0

    public init(defaults: UserDefaults = .standard) { storage = .defaults(defaults) }

    private init(storage: Storage) { self.storage = storage }

    /// A store that lives in memory and is gone with it, for tests, previews and fixtures.
    public static func ephemeral() -> SettingsStore { SettingsStore(storage: .memory) }

    /// Whether the store keeps its values in memory only.
    var isInMemory: Bool {
        if case .memory = storage { return true }
        return false
    }

    /// The stored value, or the key's default when there is none or it cannot be read (a format that changed): the
    /// second is logged, once per key until the key is written again.
    public func get<Value>(_ key: SettingsKey<Value>) -> Value {
        _ = revision
        guard let data = data(forKey: key.name) else { return key.defaultValue }
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            if unreadable.insert(key.name).inserted {
                let reason = String(describing: error)
                log.error("could not read \(key.name, privacy: .public), using its default: \(reason, privacy: .public)")
            }
            return key.defaultValue
        }
    }

    public func set<Value>(_ key: SettingsKey<Value>, _ value: Value) {
        if let data = try? encoder.encode(value) { store(data, forKey: key.name) }
        unreadable.remove(key.name)
        revision &+= 1
    }

    public func reset<Value>(_ key: SettingsKey<Value>) {
        store(nil, forKey: key.name)
        unreadable.remove(key.name)
        revision &+= 1
    }

    private func data(forKey name: String) -> Data? {
        switch storage {
        case .defaults(let defaults): defaults.data(forKey: name)
        case .memory: memory[name]
        }
    }

    private func store(_ data: Data?, forKey name: String) {
        switch storage {
        case .defaults(let defaults):
            if let data { defaults.set(data, forKey: name) } else { defaults.removeObject(forKey: name) }
        case .memory:
            memory[name] = data
        }
    }

    /// Two-way binding for SwiftUI controls.
    public func binding<Value>(_ key: SettingsKey<Value>) -> Binding<Value> {
        Binding(get: { self.get(key) }, set: { self.set(key, $0) })
    }
}

/// App-wide keys that more than one target reads.
public enum CoreSettings {
    /// Module ids the user has switched off.
    public static let disabledModules = SettingsKey<[String]>("core.disabledModules", default: [])
    /// Opt-in module ids the user has switched on.
    public static let enabledModules = SettingsKey<[String]>("core.enabledModules", default: [])
    /// Modules that are off until turned on in Settings: tools that only some people have a use for, and the two that
    /// read what is private (the clipboard, the screenshot folder), for which turning them on is the consent.
    public static let optInModules: Set<ModuleID> = [.clipboard, .screenshots, .devServers, .builds, .pullRequests, .phones]

    /// Whether a module runs and shows in the notch.
    /// - Parameter fixtures: a `--fixtures` run, which shows every module with its sample data.
    @MainActor
    public static func isEnabled(_ id: ModuleID, in settings: SettingsStore, fixtures: Bool = false) -> Bool {
        if optInModules.contains(id) { return fixtures || settings.get(enabledModules).contains(id.rawValue) }
        return !settings.get(disabledModules).contains(id.rawValue)
    }

    @MainActor
    public static func setEnabled(_ id: ModuleID, _ on: Bool, in settings: SettingsStore) {
        let optIn = optInModules.contains(id)
        let key = optIn ? enabledModules : disabledModules
        var listed = Set(settings.get(key))
        // One list names what is on, the other what is off.
        if on == optIn { listed.insert(id.rawValue) } else { listed.remove(id.rawValue) }
        settings.set(key, listed.sorted())
    }

    /// Clipboard and Screenshots once had a second switch, inside their tab (`tabSwitch`), under Settings' own; now
    /// Settings' switch is the only one. A module whose tab switch was on, and that was not switched off in Settings,
    /// stays on; every other one is off, as it did nothing before either. The old switch is removed, so this runs once
    /// in effect, and a module turned off later is never turned back on by it.
    @MainActor
    public static func migrateTabSwitch(_ id: ModuleID, tabSwitch: SettingsKey<Bool>, in settings: SettingsStore) {
        guard settings.get(tabSwitch) else { return }
        settings.reset(tabSwitch)
        if !settings.get(disabledModules).contains(id.rawValue) { setEnabled(id, true, in: settings) }
    }
}
