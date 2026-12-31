import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

@Suite("Device reconciliation & multi-process attribution")
struct ReconciliationTests {
    private func action(
        preferred: String,
        available: [String],
        defaultUID: String?,
        isAppPresent: Bool = true,
        isUnity: Bool = false,
        existingTarget: String?,
        existingProcesses: [AudioObjectID] = [1],
        desiredProcesses: [AudioObjectID] = [1],
        existingSampleRate: Double? = nil,
        desiredSampleRate: Double? = nil
    ) -> TapReconciliationAction {
        let desiredTarget = TapTargetResolver.targetDeviceUID(
            preferredOutputUID: preferred,
            availableDeviceUIDs: available,
            defaultOutputUID: defaultUID
        )
        return TapTargetResolver.action(
            isAppPresent: isAppPresent,
            isUnityPassThrough: isUnity,
            existingTargetUID: existingTarget,
            existingProcessObjectIDs: existingProcesses,
            desiredTargetUID: desiredTarget,
            desiredProcessObjectIDs: desiredProcesses,
            existingSampleRate: existingSampleRate,
            desiredSampleRate: desiredSampleRate
        )
    }

    @Test("Default-routed app follows default output change and repeated notifications are idempotent")
    func defaultRouteFollowsDefaultOutput() {
        // Default changes from A to B: desired target becomes B, existing tap is on A.
        #expect(action(preferred: "default", available: ["A", "B"], defaultUID: "B", existingTarget: "A") == .restart)
        // After recreation on B, repeating the same notification keeps the tap.
        #expect(action(preferred: "default", available: ["A", "B"], defaultUID: "B", existingTarget: "B") == .keep)
        #expect(action(preferred: "default", available: ["A", "B"], defaultUID: "B", existingTarget: "B") == .keep)
    }

    @Test("Explicit route remains unchanged when default output changes")
    func explicitRouteIgnoresDefaultChange() {
        #expect(TapTargetResolver.targetDeviceUID(
            preferredOutputUID: "USB",
            availableDeviceUIDs: ["BuiltIn", "USB"],
            defaultOutputUID: "BuiltIn"
        ) == "USB")
        #expect(action(preferred: "USB", available: ["BuiltIn", "USB"], defaultUID: "BuiltIn", existingTarget: "USB") == .keep)
        #expect(action(preferred: "USB", available: ["BuiltIn", "USB"], defaultUID: "HDMI", existingTarget: "USB") == .keep)
    }

    @Test("Explicit device disappearance falls back to default and returning device restores explicit route")
    func explicitDeviceDisappearAndReturn() {
        // USB disappears: explicit route falls back to current default BuiltIn.
        #expect(TapTargetResolver.targetDeviceUID(
            preferredOutputUID: "USB",
            availableDeviceUIDs: ["BuiltIn"],
            defaultOutputUID: "BuiltIn"
        ) == "BuiltIn")
        #expect(action(preferred: "USB", available: ["BuiltIn"], defaultUID: "BuiltIn", existingTarget: "USB") == .restart)

        // After fallback tap is on BuiltIn, repeated notifications keep it.
        #expect(action(preferred: "USB", available: ["BuiltIn"], defaultUID: "BuiltIn", existingTarget: "BuiltIn") == .keep)

        // USB returns: preferred explicit route becomes available again and tap moves back.
        #expect(TapTargetResolver.targetDeviceUID(
            preferredOutputUID: "USB",
            availableDeviceUIDs: ["BuiltIn", "USB"],
            defaultOutputUID: "BuiltIn"
        ) == "USB")
        #expect(action(preferred: "USB", available: ["BuiltIn", "USB"], defaultUID: "BuiltIn", existingTarget: "BuiltIn") == .restart)
        #expect(action(preferred: "USB", available: ["BuiltIn", "USB"], defaultUID: "BuiltIn", existingTarget: "USB") == .keep)
    }

    @Test("Missing default output or no active processes stops the tap")
    func stopsWhenNoTargetOrProcess() {
        #expect(TapTargetResolver.targetDeviceUID(
            preferredOutputUID: "default",
            availableDeviceUIDs: [],
            defaultOutputUID: nil
        ) == nil)
        #expect(action(preferred: "default", available: [], defaultUID: nil, existingTarget: "BuiltIn") == .stop)
        #expect(action(preferred: "default", available: ["A"], defaultUID: "A", existingTarget: "A", desiredProcesses: []) == .stop)
        #expect(action(preferred: "default", available: ["A"], defaultUID: "A", isUnity: true, existingTarget: "A") == .stop)
    }

    @Test("App termination stops its tap, while a present app keeps its tap when route/processes are unchanged")
    func appLifecycleDuringReconciliation() {
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            isAppPresent: false,
            existingTarget: "A"
        ) == .stop)

        // App remains running but temporarily idle: tap stays active so processing
        // resumes without teardown when audio restarts.
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            isAppPresent: true,
            existingTarget: "A"
        ) == .keep)

        // A helper process change alters the process object set and requires recreation.
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            existingTarget: "A",
            existingProcesses: [1],
            desiredProcesses: [1, 2]
        ) == .restart)
    }

    @Test("Sample-rate change with unchanged UID and process set restarts the tap")
    func sampleRateChangeRestartsTap() {
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            existingTarget: "A",
            existingSampleRate: 48_000,
            desiredSampleRate: 44_100
        ) == .restart)
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            existingTarget: "A",
            existingSampleRate: 48_000,
            desiredSampleRate: 96_000
        ) == .restart)
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            existingTarget: "A",
            existingSampleRate: 48_000,
            desiredSampleRate: 48_000
        ) == .keep)
        // Sub-Hz measurement noise does not churn the tap.
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            existingTarget: "A",
            existingSampleRate: 48_000,
            desiredSampleRate: 48_000.2
        ) == .keep)
        // Legacy handles without a stored rate keep their tap.
        #expect(action(
            preferred: "default",
            available: ["A"],
            defaultUID: "A",
            existingTarget: "A",
            desiredSampleRate: 48_000
        ) == .keep)
        #expect(TapTargetResolver.effectiveSampleRate(0) == 48_000)
        #expect(TapTargetResolver.effectiveSampleRate(.nan) == 48_000)
        #expect(TapTargetResolver.effectiveSampleRate(44_100) == 44_100)
    }

    @Test("Sample-rate observer planner tracks target identity across object-ID reuse")
    func sampleRateObservationPlanner() {
        var planner = SampleRateObservationPlanner()
        let builtIn = SampleRateObserverKey(deviceObjectID: 10, deviceUID: "BuiltIn")
        let first = planner.update(targets: [builtIn])
        #expect(first.added == [builtIn])
        #expect(first.removed.isEmpty)

        let unchanged = planner.update(targets: [builtIn])
        #expect(unchanged.added.isEmpty)
        #expect(unchanged.removed.isEmpty)

        // Same object ID reused for a different device UID requires replacing the
        // listener so notifications apply to the correct target.
        let reused = SampleRateObserverKey(deviceObjectID: 10, deviceUID: "USB")
        let replaced = planner.update(targets: [reused])
        #expect(replaced.added == [reused])
        #expect(replaced.removed == [builtIn])

        let emptied = planner.update(targets: [])
        #expect(emptied.added.isEmpty)
        #expect(emptied.removed == [reused])
    }

    @Test("Multiple helper processes aggregate under one app without duplicates")
    func multiProcessAggregation() {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        let processes: [DiscoveredAudioProcess] = [
            DiscoveredAudioProcess(objectID: 10, pid: 100, bundleID: "com.example.app", isPlaying: false),
            DiscoveredAudioProcess(objectID: 11, pid: 101, bundleID: "com.example.app.helper", isPlaying: true),
            DiscoveredAudioProcess(objectID: 12, pid: 102, bundleID: "com.example.app.helper", isPlaying: false),
            DiscoveredAudioProcess(objectID: 11, pid: 101, bundleID: "com.example.app.helper", isPlaying: true),
            DiscoveredAudioProcess(objectID: unknown, pid: 103, bundleID: "com.example.app", isPlaying: true),
            DiscoveredAudioProcess(objectID: 20, pid: 200, bundleID: "com.other.app", isPlaying: false)
        ]

        let ownerByObject: [AudioObjectID: String] = [
            10: "com.example.app",
            11: "com.example.app",
            12: "com.example.app",
            20: "com.other.app"
        ]
        let groups = ProcessAttribution.group(processes: processes) { ownerByObject[$0.objectID] }

        #expect(groups["com.example.app"] == ProcessAttributionGroup(processObjectIDs: [10, 11, 12], isPlaying: true))
        #expect(groups["com.other.app"] == ProcessAttributionGroup(processObjectIDs: [20], isPlaying: false))
        #expect(groups.count == 2)

        // Deterministic regardless of discovery order.
        let reordered = ProcessAttribution.group(processes: processes.reversed()) { ownerByObject[$0.objectID] }
        #expect(reordered == groups)
    }

    @Test("Process resolution deduplicates, drops stale IDs, and falls back only when needed")
    func processObjectResolution() {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        let alive: Set<AudioObjectID> = [7, 3]
        let resolver: (AudioObjectID) -> Bool = { alive.contains($0) }

        let resolved = ProcessObjectResolution.resolve(
            candidateIDs: [7, 3, 7, 99, unknown],
            isAlive: resolver,
            fallback: { 42 }
        )
        #expect(resolved == [3, 7])

        // All candidates stale: use a fresh translated fallback if alive.
        let fallbackAlive = ProcessObjectResolution.resolve(
            candidateIDs: [99, 100],
            isAlive: { $0 == 42 },
            fallback: { 42 }
        )
        #expect(fallbackAlive == [42])

        // Stale fallback or unknown fallback yields empty (no tap creation).
        let noFallback = ProcessObjectResolution.resolve(
            candidateIDs: [99],
            isAlive: { _ in false },
            fallback: { 42 }
        )
        #expect(noFallback.isEmpty)

        let unknownFallback = ProcessObjectResolution.resolve(
            candidateIDs: [99],
            isAlive: { _ in false },
            fallback: { unknown }
        )
        #expect(unknownFallback.isEmpty)

        #expect(ProcessObjectResolution.normalizedTapProcessIDs([7, 3, 7, unknown]) == [3, 7])
    }

    @Test("Live process map rejects reused object IDs with mismatched PIDs")
    func liveProcessMapRejectsPIDReuse() {
        // Object 3 was recorded as PID 100 but is now live as PID 999, and
        // object 99 was recorded under a helper PID but is now a different PID.
        let live: [AudioObjectID: pid_t] = [7: 100, 3: 999, 42: 300, 99: 1]
        let expected: [AudioObjectID: pid_t] = [7: 100, 3: 100, 42: 300, 99: 555]
        let resolved = ProcessObjectResolution.resolve(
            candidateIDs: [7, 3, 42, 99, 7],
            livePIDs: live,
            expectedProcessPIDs: expected,
            expectedAppPID: 100,
            fallback: { nil }
        )
        #expect(resolved == [7, 42])

        // All candidates invalid/reused: a live fallback object only succeeds
        // when its PID matches the expected main app PID.
        let fallbackAccepted = ProcessObjectResolution.resolve(
            candidateIDs: [3],
            livePIDs: [3: 999, 50: 100],
            expectedProcessPIDs: [3: 100],
            expectedAppPID: 100,
            fallback: { 50 }
        )
        #expect(fallbackAccepted == [50])

        let fallbackRejected = ProcessObjectResolution.resolve(
            candidateIDs: [3],
            livePIDs: [3: 999, 50: 777],
            expectedProcessPIDs: [3: 100],
            expectedAppPID: 100,
            fallback: { 50 }
        )
        #expect(fallbackRejected.isEmpty)

        // Missing per-object PID metadata falls back to the app main PID.
        let mainPID = ProcessObjectResolution.resolve(
            candidateIDs: [5],
            livePIDs: [5: 100],
            expectedProcessPIDs: [:],
            expectedAppPID: 100,
            fallback: { nil }
        )
        #expect(mainPID == [5])
        let reusedMain = ProcessObjectResolution.resolve(
            candidateIDs: [5],
            livePIDs: [5: 101],
            expectedProcessPIDs: [:],
            expectedAppPID: 100,
            fallback: { nil }
        )
        #expect(reusedMain.isEmpty)
    }

    @Test("Owner cache signature compares structured process and app identities")
    func ownerCacheSignatureEquality() {
        let base = ProcessOwnerCacheSignature(
            apps: [ProcessOwnerAppKey(bundleID: "com.example.app", pid: 100)],
            processes: [
                ProcessOwnerProcessKey(objectID: 5, pid: 101, bundleID: "com.example.app.helper"),
                ProcessOwnerProcessKey(objectID: 6, pid: 102, bundleID: nil)
            ]
        )
        let same = ProcessOwnerCacheSignature(
            apps: [ProcessOwnerAppKey(bundleID: "com.example.app", pid: 100)],
            processes: [
                ProcessOwnerProcessKey(objectID: 5, pid: 101, bundleID: "com.example.app.helper"),
                ProcessOwnerProcessKey(objectID: 6, pid: 102, bundleID: nil)
            ]
        )
        #expect(base == same)
        #expect(base != ProcessOwnerCacheSignature(
            apps: [ProcessOwnerAppKey(bundleID: "com.example.app", pid: 200)],
            processes: base.processes
        ))
        #expect(base != ProcessOwnerCacheSignature(
            apps: base.apps,
            processes: [
                ProcessOwnerProcessKey(objectID: 5, pid: 999, bundleID: "com.example.app.helper"),
                ProcessOwnerProcessKey(objectID: 6, pid: 102, bundleID: nil)
            ]
        ))
        // Missing bundle ID and a source bundle ID previously collided in string
        // interpolation; structured fields keep them distinct.
        #expect(ProcessOwnerProcessKey(objectID: 6, pid: 102, bundleID: nil)
            != ProcessOwnerProcessKey(objectID: 6, pid: 102, bundleID: ""))
    }

    @Test("Tap description contains all intended process IDs without duplicates")
    func tapDescriptionIncludesAllProcesses() {
        let description = AudioTapEngine.makeProcessTapDescription(
            appName: "Example",
            processObjectIDs: [12, 10, 11, 10, AudioObjectID(kAudioObjectUnknown)],
            uuid: UUID()
        )
        #expect(description.processes == [10, 11, 12])
        #expect(description.name == "ToneTap Example")
        #expect(description.isPrivate)
        #expect(description.muteBehavior == .mutedWhenTapped)
    }
}
