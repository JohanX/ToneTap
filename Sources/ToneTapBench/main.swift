import AudioToolbox
import CoreAudio
import Foundation
import ToneTapCore

// Lightweight deterministic microbenchmark harness for the pure/hot code paths
// that can run headlessly. Runtime UI/CoreAudio metrics are captured manually
// per docs/PROFILING.md.

func measure(_ label: String, iterations: Int, _ block: () -> Void) {
    // Warm up caches/setup before timing.
    block()
    block()
    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<iterations {
        block()
    }
    let end = DispatchTime.now().uptimeNanoseconds
    let totalNS = Double(end - start)
    let perCall = totalNS / Double(iterations)
    let formatted: String
    if perCall >= 1_000_000 {
        formatted = String(format: "%.3f ms", perCall / 1_000_000)
    } else if perCall >= 1_000 {
        formatted = String(format: "%.2f us", perCall / 1_000)
    } else {
        formatted = String(format: "%.0f ns", perCall)
    }
    print(String(format: "%-42@ %@ (n=%d)", label as NSString, formatted as NSString, iterations))
}

let iterations = max(1, Int(CommandLine.arguments.dropFirst().first ?? "1000") ?? 1000)

// 1. EQ response curve (UI body cost when recomputed per render).
let responseBands: [Float] = [3, 2, 1, 0, -1, 2, 4, 5, 3, 1]
measure("EQResponse.responseCurveDB (73 pts)", iterations: max(100, iterations / 5)) {
    _ = EQResponse.responseCurveDB(
        bandsDB: responseBands,
        preampDB: -2,
        highPassHz: 120,
        enabled: true,
        steps: 72
    )
}

// 2. Real-time DSP process() execution for a full 10-band + HPF stereo block.
let frames = 512
let sampleCount = frames * 2
let inData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
let outData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
for i in 0..<sampleCount {
    inData[i] = Float(sin(Double(i) * 0.03)) * 0.05
}
let inputList = AudioBufferList.allocate(maximumBuffers: 1)
let outputList = AudioBufferList.allocate(maximumBuffers: 1)
defer {
    inData.deallocate()
    outData.deallocate()
    free(inputList.unsafeMutablePointer)
    free(outputList.unsafeMutablePointer)
}
inputList[0] = AudioBuffer(
    mNumberChannels: 2,
    mDataByteSize: UInt32(sampleCount * MemoryLayout<Float>.size),
    mData: UnsafeMutableRawPointer(inData)
)
outputList[0] = AudioBuffer(
    mNumberChannels: 2,
    mDataByteSize: UInt32(sampleCount * MemoryLayout<Float>.size),
    mData: UnsafeMutableRawPointer(outData)
)
let processor = EQProcessor(sampleRate: 48_000)
processor.configure(
    bandsDB: responseBands,
    preampDB: -2,
    highPassHz: 120,
    enabled: true,
    magicBoost: false
)
measure("EQProcessor.process 10-band+HPF 512 fr", iterations: max(100, iterations / 2)) {
    processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
}
let bypassedProcessor = EQProcessor(sampleRate: 48_000)
bypassedProcessor.configure(bandsDB: responseBands, preampDB: -2, highPassHz: 120, enabled: false)
measure("EQProcessor.process bypassed 512 fr", iterations: max(100, iterations / 2)) {
    bypassedProcessor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
}

// 2b. Limiter-heavy block (overdrive enabled, hot input above threshold).
let loudData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
for i in 0..<sampleCount {
    loudData[i] = Float(sin(Double(i) * 0.03)) * 0.6
}
let loudInput = AudioBufferList.allocate(maximumBuffers: 1)
defer {
    loudData.deallocate()
    free(loudInput.unsafeMutablePointer)
}
loudInput[0] = AudioBuffer(
    mNumberChannels: 2,
    mDataByteSize: UInt32(sampleCount * MemoryLayout<Float>.size),
    mData: UnsafeMutableRawPointer(loudData)
)
let loudProcessor = EQProcessor(sampleRate: 48_000)
loudProcessor.configure(bandsDB: responseBands, preampDB: -2, highPassHz: 120, enabled: true, magicBoost: false)
loudProcessor.setGain(4.0)
measure("EQProcessor.process overdriven 512 fr", iterations: max(100, iterations / 2)) {
    loudProcessor.process(input: loudInput.unsafePointer, output: outputList.unsafeMutablePointer)
}

// 3. Meter quantization for many running apps.
let rawLevels: [String: Float] = Dictionary(uniqueKeysWithValues: (0..<50).map {
    ("com.example.app\($0)", Float($0 % 10) / 10.0)
})
measure("MeterLevelQuantizer 50 apps", iterations: iterations * 10) {
    _ = MeterLevelQuantizer.activeSegments(for: rawLevels)
}

// 4. Process map resolution for many candidates (poll hot path).
let candidateIDs: [AudioObjectID] = (1...100).map { AudioObjectID($0) }
let livePIDs: [AudioObjectID: pid_t] = Dictionary(uniqueKeysWithValues: candidateIDs.map { ($0, pid_t($0)) })
let expectedPIDs: [AudioObjectID: pid_t] = Dictionary(uniqueKeysWithValues: candidateIDs.map { ($0, pid_t($0)) })
measure("ProcessObjectResolution 100 candidates", iterations: iterations * 5) {
    _ = ProcessObjectResolution.resolve(
        candidateIDs: candidateIDs,
        livePIDs: livePIDs,
        expectedProcessPIDs: expectedPIDs,
        expectedAppPID: 1,
        fallback: { nil }
    )
}

// 5. Persistence encode/decode for a realistic app-settings dictionary.
var settingsMap: [String: AppAudioSettings] = [:]
for i in 0..<20 {
    var settings = AppAudioSettings.standard
    settings.volume = 1.25
    settings.bandsDB = responseBands
    settings.highPassHz = 120
    settingsMap["com.example.app\(i)"] = settings
}
var storage: [String: Data] = [:]
let store = EnginePersistenceStore(
    read: { storage[$0] },
    write: { key, data in
        if let data { storage[key] = data } else { storage.removeValue(forKey: key) }
    }
)
measure("Persistence save+load 20 app settings", iterations: max(50, iterations / 4)) {
    store.saveAppSettings(settingsMap)
    _ = store.load()
}
