import Foundation

/// Pure presentation state for the menu-bar status item. Comparing this value
/// lets the app delegate skip redundant AppKit updates when the muted flag and
/// rounded percentage are unchanged.
public struct StatusItemPresentation: Equatable, Sendable {
    public let symbolName: String
    public let title: String
    public let muted: Bool
    public let percent: Int

    public static func make(volume: Float, muted: Bool) -> StatusItemPresentation {
        let safeVolume = volume.isFinite ? max(0, min(1, volume)) : 0
        let percent = Int((safeVolume * 100).rounded())
        return StatusItemPresentation(
            symbolName: muted ? "speaker.slash.fill" : "slider.horizontal.3",
            title: muted ? " Muted" : " \(percent)%",
            muted: muted,
            percent: percent
        )
    }
}
