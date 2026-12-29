import SwiftUI

struct ToneTapPalette {
    let isDark: Bool

    var glassFill: Color { isDark ? Color(red: 0.085, green: 0.095, blue: 0.125).opacity(0.92) : Color.white.opacity(0.94) }
    var border: Color { isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.13) }
    var subtleBorder: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08) }
    var divider: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07) }
    var controlBg: Color { isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.03) }
    var controlHover: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06) }
    var recessedBg: Color { isDark ? Color.black.opacity(0.32) : Color.black.opacity(0.035) }
    var textPrimary: Color { isDark ? Color.white.opacity(0.95) : Color(red: 0.06, green: 0.09, blue: 0.16) }
    var textSecondary: Color { isDark ? Color.white.opacity(0.56) : Color(red: 0.36, green: 0.42, blue: 0.50) }
    var accent: Color { isDark ? Color(red: 0.231, green: 0.557, blue: 1.0) : Color(red: 0.039, green: 0.400, blue: 0.902) }
    var accentSoft: Color { accent.opacity(isDark ? 0.16 : 0.10) }
    var amber: Color { isDark ? Color(red: 0.96, green: 0.65, blue: 0.14) : Color(red: 0.85, green: 0.47, blue: 0.02) }
    var amberSoft: Color { amber.opacity(isDark ? 0.20 : 0.14) }
    var danger: Color { isDark ? Color(red: 1.0, green: 0.46, blue: 0.44) : Color(red: 0.80, green: 0.12, blue: 0.12) }
    var dangerSoft: Color { isDark ? Color(red: 1.0, green: 0.34, blue: 0.32).opacity(0.16) : Color.red.opacity(0.09) }
    var track: Color { isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12) }
    var thumb: Color { isDark ? Color(red: 0.95, green: 0.96, blue: 0.97) : Color.white }
}
