import Foundation
import Testing
@testable import ToneTapCore

@Suite("Engine error source isolation")
struct EngineErrorStateTests {
    @Test("Clearing one error source never erases another")
    func sourceIsolation() {
        var store = EngineErrorStore()
        #expect(store.current == nil)
        #expect(store.isEmpty)

        store.set("tap A failed", for: .appTap("com.a"))
        store.set("tap B failed", for: .appTap("com.b"))
        #expect(store.current == "tap A failed")
        #expect(store.message(for: .appTap("com.a")) == "tap A failed")
        #expect(store.message(for: .appTap("com.b")) == "tap B failed")

        // Stopping app A clears only A's error; B's remains visible.
        store.set(nil, for: .appTap("com.a"))
        #expect(store.current == "tap B failed")
        #expect(store.message(for: .appTap("com.a")) == nil)

        // Master output error takes priority and its active-path nil clear
        // reveals (does not cross-clear) the remaining app-tap error.
        store.set("master failed", for: .masterOutput)
        #expect(store.current == "master failed")
        store.set(nil, for: .masterOutput)
        #expect(store.current == "tap B failed")

        // Device/query/switch sources are independent as well.
        store.set(nil, for: .appTap("com.b"))
        store.set("query failed", for: .deviceQuery)
        store.set("output switch failed", for: .outputSwitch)
        store.set("input switch failed", for: .inputSwitch)
        #expect(store.current == "query failed")
        store.set(nil, for: .deviceQuery)
        #expect(store.current == "output switch failed")
        store.set("", for: .outputSwitch)
        #expect(store.current == "input switch failed")
        store.set(nil, for: .inputSwitch)
        #expect(store.current == nil)
        #expect(store.isEmpty)
    }
}
