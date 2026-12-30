import AppKit
import SwiftUI
import ToneTapCore

struct ThemeSegmentedControl: View {
    @Binding var selection: String
    let palette: ToneTapPalette

    private let options: [(id: String, label: String)] = ThemeMode.allCases.map {
        ($0.rawValue, $0.rawValue.capitalized)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.id) { option in
                let isSelected = selection == option.id
                Button(action: { selection = option.id }) {
                    Text(option.label)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.white : palette.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? palette.accent : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(palette.recessedBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.subtleBorder, lineWidth: 1)
        )
    }
}
