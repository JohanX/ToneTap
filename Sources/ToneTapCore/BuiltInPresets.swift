import Foundation

/// Built-in EQ presets available to every user.
public enum BuiltInPresets {
    public static let all: [EQPreset] = [
        EQPreset(id: "flat", name: "Flat", preampDB: 0.0, bandsDB: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0], isCustom: false),
        EQPreset(id: "studio-reference", name: "Studio Reference", preampDB: -1.0, bandsDB: [1.5, 1.0, 0.0, -0.5, 0.0, 0.5, 1.0, 1.5, 1.0, 0.5], isCustom: false),
        EQPreset(id: "bass-boost", name: "Bass Boost", preampDB: -3.0, bandsDB: [6.0, 5.5, 4.0, 2.0, 0.5, 0.0, 0.0, 0.5, 1.0, 1.0], isCustom: false),
        EQPreset(id: "vocal-clarity", name: "Vocal Clarity", preampDB: -1.5, bandsDB: [-4.0, -3.0, -1.5, 0.0, 1.5, 3.0, 4.5, 3.5, 1.5, -1.0], isCustom: false),
        EQPreset(id: "podcast-voice", name: "Podcast Voice", preampDB: -2.0, bandsDB: [-6.0, -3.5, 1.5, 1.0, -1.5, 1.0, 3.5, 3.0, 1.5, -1.5], isCustom: false),
        EQPreset(id: "late-night", name: "Late Night", preampDB: -2.0, bandsDB: [-5.0, -3.5, -1.0, 1.0, 2.0, 2.5, 1.5, 0.0, -2.0, -4.0], isCustom: false),
        EQPreset(id: "acoustic", name: "Acoustic", preampDB: -1.5, bandsDB: [2.0, 2.5, 1.5, 0.5, 1.0, 1.5, 2.5, 3.0, 2.5, 1.5], isCustom: false),
        EQPreset(id: "electronic", name: "Electronic", preampDB: -2.5, bandsDB: [4.5, 4.0, 2.0, 0.0, -1.5, 0.5, 1.5, 3.0, 4.0, 3.5], isCustom: false),
        EQPreset(id: "classical", name: "Classical", preampDB: -1.0, bandsDB: [2.0, 1.5, 1.0, 0.0, 0.0, 0.0, 0.5, 2.0, 2.5, 3.0], isCustom: false),
        EQPreset(id: "treble-sparkle", name: "Treble Sparkle", preampDB: -2.0, bandsDB: [-1.0, -0.5, 0.0, 0.0, 0.5, 1.5, 3.0, 4.5, 5.5, 5.0], isCustom: false)
    ]
}
