import Foundation
import KiteloopCore
import os
@testable import KiteloopFoundation

/// A keeper that holds its secrets in memory, for a test that needs one
/// without the Keychain — and one that can be told to refuse, the way a
/// locked Keychain does.
package final class MemorySecrets: SecretKeeping {
    package struct Refused: Error, Equatable {
        package init() {}
    }

    private struct State {
        var kept: [String: String] = [:]
        var refuses = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    package init(_ kept: [String: String] = [:]) {
        state.withLock { $0.kept = kept }
    }

    /// Everything kept, by name.
    package var kept: [String: String] { state.withLock { $0.kept } }

    /// Whether every call is refused from here on.
    package var refuses: Bool {
        get { state.withLock { $0.refuses } }
        set { state.withLock { $0.refuses = newValue } }
    }

    package func read(_ name: String) throws -> String? {
        try state.withLock { state in
            if state.refuses { throw Refused() }
            return state.kept[name]
        }
    }

    package func write(_ value: String, as name: String) throws {
        try state.withLock { state in
            if state.refuses { throw Refused() }
            state.kept[name] = value
        }
    }

    package func remove(_ name: String) throws {
        try state.withLock { state in
            if state.refuses { throw Refused() }
            state.kept[name] = nil
        }
    }
}
