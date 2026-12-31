import Combine
import Foundation
import Testing
@testable import ToneTapCore

@Suite("Energy-conscious metering, polling, and reconciliation")
struct EnergyPolicyTests {
    @Test("Meter quantization matches the eight-segment visual thresholds")
    func meterQuantizationThresholds() {
        #expect(MeterLevelQuantizer.activeSegments(for: 0) == 0)
        #expect(MeterLevelQuantizer.activeSegments(for: -0.5) == 0)
        #expect(MeterLevelQuantizer.activeSegments(for: .nan) == 0)

        // First threshold is 1/8 * 0.85 = 0.10625.
        #expect(MeterLevelQuantizer.activeSegments(for: 0.10624) == 0)
        #expect(MeterLevelQuantizer.activeSegments(for: 0.10625) == 1)
        #expect(MeterLevelQuantizer.activeSegments(for: 0.25) == 2)
        #expect(MeterLevelQuantizer.activeSegments(for: 0.8499) == 7)
        #expect(MeterLevelQuantizer.activeSegments(for: 0.85) == 8)
        #expect(MeterLevelQuantizer.activeSegments(for: 1.0) == 8)
        #expect(MeterLevelQuantizer.activeSegments(for: 2.0) == 8)

        let quantized = MeterLevelQuantizer.activeSegments(for: [
            "playing": 0.25,
            "muted": 0.0,
            "loud": 1.0
        ])
        #expect(quantized == ["playing": 2, "loud": 8])
    }

    @Test("Meter model publishes only when visible segments change")
    @MainActor
    func meterModelSuppressesUnchangedUpdates() {
        let model = MeterLevelsModel()
        var changes = 0
        let cancellable = model.objectWillChange.sink { changes += 1 }
        defer { cancellable.cancel() }

        #expect(model.activeSegments(for: "app") == 0)

        model.update(rawLevels: ["app": 0.25])
        #expect(changes == 1)
        #expect(model.activeSegments(for: "app") == 2)

        // Raw level changes within the same segment bucket must not invalidate UI.
        model.update(rawLevels: ["app": 0.27])
        #expect(changes == 1)
        model.update(rawLevels: ["app": 0.25])
        #expect(changes == 1)

        model.update(rawLevels: ["app": 0.0])
        #expect(changes == 2)
        #expect(model.activeSegments(for: "app") == 0)

        // Clearing an already-empty model or setting zero is a no-op.
        model.clear()
        model.setLevel(0, for: "app")
        #expect(changes == 2)

        model.setLevel(1.0, for: "app")
        #expect(changes == 3)
        #expect(model.activeSegments(for: "app") == 8)
        model.setLevel(1.0, for: "app")
        #expect(changes == 3)
    }

    @Test("Playing-state polling runs only when visible or configured work exists")
    func pollingPolicy() {
        #expect(PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: true,
            hasActiveTaps: false,
            hasConfiguredNonUnityApps: false
        ))
        #expect(PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: false,
            hasActiveTaps: true,
            hasConfiguredNonUnityApps: false
        ))
        #expect(PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: false,
            hasActiveTaps: false,
            hasConfiguredNonUnityApps: true
        ))
        #expect(!PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: false,
            hasActiveTaps: false,
            hasConfiguredNonUnityApps: false
        ))
        // A missing required global software tap must keep polling alive so it
        // can retry after permission is granted.
        #expect(PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: false,
            hasActiveTaps: false,
            hasConfiguredNonUnityApps: false,
            needsSoftwareTapRetry: true
        ))
        #expect(!PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: false,
            hasActiveTaps: false,
            hasConfiguredNonUnityApps: false,
            needsSoftwareTapRetry: true,
            isShuttingDown: true
        ))
        #expect(!PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: true,
            hasActiveTaps: true,
            hasConfiguredNonUnityApps: true,
            isShuttingDown: true
        ))
    }

    @Test("Tap DSP fingerprint ignores metadata and gain-only edits")
    func tapDSPFingerprint() {
        var settings = AppAudioSettings.standard
        let initial = TapDSPConfiguration(settings: settings)

        settings.pinned = true
        settings.eqPresetID = "custom-modified"
        settings.overdriveEnabled = true
        settings.volume = 1.8
        settings.stereoPan = 0.4
        #expect(TapDSPConfiguration(settings: settings) == initial)

        settings.bandsDB[3] = 4.0
        let equalized = TapDSPConfiguration(settings: settings)
        #expect(equalized != initial)

        settings.bandsDB[3] = 0.0
        #expect(TapDSPConfiguration(settings: settings) == initial)

        settings.eqEnabled = false
        #expect(TapDSPConfiguration(settings: settings) != initial)
        settings.eqEnabled = true

        settings.magicBoost = true
        #expect(TapDSPConfiguration(settings: settings) != initial)
        settings.magicBoost = false

        settings.highPassHz = 120
        #expect(TapDSPConfiguration(settings: settings) != initial)
    }

    @Test("Running app equality compares discovery-relevant fields")
    func runningAppEquality() {
        let base = RunningAudioApp(
            bundleID: "com.example.app",
            pid: 10,
            displayName: "Example",
            icon: nil,
            processObjectIDs: [1, 2],
            isPlayingAudio: false
        )
        #expect(base == RunningAudioApp(
            bundleID: "com.example.app",
            pid: 10,
            displayName: "Example",
            icon: nil,
            processObjectIDs: [1, 2],
            isPlayingAudio: false
        ))

        var playing = base
        playing.isPlayingAudio = true
        #expect(playing != base)

        var changedProcesses = base
        changedProcesses.processObjectIDs = [1]
        #expect(changedProcesses != base)

        var withPIDs = base
        withPIDs.processObjectPIDs = [1: 10, 2: 11]
        #expect(withPIDs != base)
        var reusedPID = withPIDs
        reusedPID.processObjectPIDs = [1: 10, 2: 99]
        #expect(reusedPID != withPIDs)
    }
}
