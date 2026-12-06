// The iPhone-integration switches of owner decision D22, kept in `UserDefaults` in the App and in a
// `MemoryKeyValueStore` in tests. Only Bools are stored; nothing about a call, a contact, a number or a name.
//
// Merge note: claude/d22-calls adds this file with switches 1 and 2. The store protocol, `MemoryKeyValueStore` and the
// struct's `store`/`init(store:)` below are the same text as there, so the two fold together at merge by taking that
// branch's version of this file; switch 3 lives in an extension (`ContactsProviderSettings.swift`) and merges as is.

import Foundation

/// The few values the settings keep. `UserDefaults` in the App; `MemoryKeyValueStore` in tests.
public protocol KeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: KeyValueStore {}

/// An in-memory store (tests, previews).
public final class MemoryKeyValueStore: KeyValueStore {
    public private(set) var values: [String: Any]

    public init(_ values: [String: Any] = [:]) { self.values = values }

    public func object(forKey key: String) -> Any? { values[key] }

    public func set(_ value: Any?, forKey key: String) {
        if let value { values[key] = value } else { values[key] = nil }
    }

    public func removeObject(forKey key: String) { values[key] = nil }
}

public struct IntegrationSettings {
    public let store: KeyValueStore

    public init(store: KeyValueStore) { self.store = store }
}
