@testable import NotchCore
import Testing

/// A stored value that no longer decodes (its format changed) reads as the default, and is logged once.
@MainActor @Suite struct SettingsUnreadableTests {
    static let text = SettingsKey<String>("test.value", default: "")
    static let number = SettingsKey<Int>("test.value", default: 7)

    @Test func anUnreadableValueIsTheDefaultAndNotedOnce() {
        let store = SettingsStore.ephemeral()
        #expect(store.get(Self.number) == 7)
        #expect(store.unreadable.isEmpty, "nothing stored is not unreadable")
        store.set(Self.text, "seven")
        #expect(store.get(Self.number) == 7)
        #expect(store.unreadable == ["test.value"])
        store.set(Self.number, 8)
        #expect(store.unreadable.isEmpty && store.get(Self.number) == 8)
    }
}
