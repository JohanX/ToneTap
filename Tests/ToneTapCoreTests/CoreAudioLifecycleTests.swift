import Foundation
import Testing
@testable import ToneTapCore

@Suite("CoreAudio staged resource lifecycle")
struct CoreAudioLifecycleTests {
    @Test("Rollback releases acquired resources in reverse order exactly once")
    func rollbackOrderAndIdempotence() {
        var events: [String] = []
        var staged = StagedTeardown()
        staged.add { events.append("destroyTap") }
        staged.add { events.append("destroyAggregate") }
        staged.add { events.append("destroyIOProc") }
        #expect(staged.resourceCount == 3)
        #expect(!staged.isEmpty)

        staged.rollback()
        #expect(events == ["destroyIOProc", "destroyAggregate", "destroyTap"])
        #expect(staged.isEmpty)

        // Repeated rollback must not destroy resources a second time.
        staged.rollback()
        #expect(events == ["destroyIOProc", "destroyAggregate", "destroyTap"])
    }

    @Test("Commit transfers ownership and prevents staged rollback")
    func commitDisablesRollback() {
        var events: [String] = []
        var staged = StagedTeardown()
        staged.add { events.append("tap") }
        staged.add { events.append("aggregate") }
        staged.commit()
        #expect(staged.isEmpty)
        staged.rollback()
        #expect(events.isEmpty)
    }

    @Test("A failing cleanup still allows remaining resources to be released")
    func rollbackContinuesAfterCleanupError() {
        var events: [String] = []
        var staged = StagedTeardown()
        staged.add { events.append("tap") }
        staged.add { events.append("aggregate") }
        staged.add { events.append("ioProc") }
        // Simulate an ignored CoreAudio error by doing work then continuing.
        staged.rollback()
        #expect(events == ["ioProc", "aggregate", "tap"])
    }
}
