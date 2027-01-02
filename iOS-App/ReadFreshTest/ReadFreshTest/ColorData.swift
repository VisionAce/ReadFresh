//
//  ColorData.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2024/1/28.
//

import SwiftUI

struct ColorData {
    private var COLOR_KEY = ColorThemeKey.COLOR_KEY
    private let userDefults = UserDefaults.standard
    
    var uiColor: UIColor {
        let result = loadColor()
        return UIColor(result)
    }
    
    var themeColor: Color {
        return loadColor()
    }
    
    func saveColor(color: Color) {
        let color = UIColor(color).cgColor
        
        if let components = color.components {
            userDefults.set(components, forKey: COLOR_KEY)
//            print(components)
//            print("Color saved!")
        }
    }
    
    func loadColor() -> Color {
        guard let array = userDefults.object(forKey: COLOR_KEY) as? [CGFloat] else { return Color.brown }
        
        let color = Color(.sRGB,
                          red: array[0],
                          green: array[1],
                          blue: array[2],
                          opacity: array[3])
//        print(color)
//        print("Color loaded!")
        return color
    }
}

enum ReadingAnnotationPreset: String, CaseIterable, Identifiable {
    case yellow, blue, red, green, purple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yellow: "黃色"
        case .blue: "藍色"
        case .red: "紅色"
        case .green: "綠色"
        case .purple: "紫色"
        }
    }

    var rgb: UInt32 {
        switch self {
        case .yellow: 0xFFF0AA
        case .blue: 0xCFE8FF
        case .red: 0xFFD6D6
        case .green: 0xD5EFDB
        case .purple: 0xE8DCFA
        }
    }
}

struct ReadingAnnotationColor {
    // Keep the color already chosen by users of the quick-mark action.
    static let highlightDefaultKey = "lastReadingHighlightColor"
    static let highlightDefaultValue = ReadingAnnotationPreset.yellow.rawValue

    static func effectiveHighlightValue(_ value: String?) -> String {
        Self(value)?.value ?? highlightDefaultValue
    }

    let value: String
    let rgb: UInt32
    let title: String

    init?(_ value: String?) {
        guard let value else { return nil }
        if let preset = ReadingAnnotationPreset(rawValue: value) {
            self.value = preset.rawValue
            rgb = preset.rgb
            title = preset.title
        } else {
            guard value.hasPrefix("#"), value.utf8.count == 7,
                  let custom = UInt32(value.dropFirst(), radix: 16), custom <= 0xFFFFFF,
                  value.uppercased() == String(format: "#%06X", custom) else { return nil }
            self.value = String(format: "#%06X", custom)
            rgb = custom
            title = "自訂顏色"
        }
    }

    static func customValue(from color: Color) -> String? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let components = UIColor(color).cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              components.count == 4, components.prefix(3).allSatisfy({ $0.isFinite }) else { return nil }
        let bytes = components.prefix(3).map { UInt32((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    var swatch: Color { Color(uiColor: uiColor()) }

    func menuSwatch(dark: Bool) -> UIImage {
        let size = CGSize(width: 18, height: 18)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let circle = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 16, height: 16))
            Self.highlightBackground(value, dark: dark).setFill()
            circle.fill()
            (dark ? UIColor.white : UIColor.black).withAlphaComponent(0.45).setStroke()
            circle.lineWidth = 1
            circle.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    static func highlightBackground(_ value: String?, dark: Bool) -> UIColor {
        guard let color = Self(value) else {
            return dark ? UIColor(red: 0.42, green: 0.29, blue: 0.05, alpha: 1)
                        : UIColor(red: 1, green: 0.87, blue: 0.46, alpha: 1)
        }
        if dark { return color.uiColor(base: 0.14, strength: 0.22) }
        if ReadingAnnotationPreset(rawValue: color.value) != nil { return color.uiColor() }
        return color.uiColor(base: 0.68, strength: 0.25)
    }

    private func uiColor(base: CGFloat = 0, strength: CGFloat = 1) -> UIColor {
        let red = CGFloat((rgb >> 16) & 255) / 255
        let green = CGFloat((rgb >> 8) & 255) / 255
        let blue = CGFloat(rgb & 255) / 255
        return UIColor(red: base + red * strength, green: base + green * strength,
                       blue: base + blue * strength, alpha: 1)
    }
}

struct ReadingAnnotationPalette: View {
    @Binding var selection: String?
    var allowsNoColor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                if allowsNoColor {
                    swatchButton(nil, title: "無色", color: nil)
                }
                ForEach(ReadingAnnotationPreset.allCases) { preset in
                    swatchButton(preset.rawValue, title: preset.title,
                                 color: ReadingAnnotationColor(preset.rawValue)?.swatch)
                }
            }
            ColorPicker(selection: Binding(
                get: { ReadingAnnotationColor(selection)?.swatch ?? Color.yellow },
                set: { if let value = ReadingAnnotationColor.customValue(from: $0) { selection = value } }
            ), supportsOpacity: false) {
                HStack {
                    Text("自訂顏色")
                    if selection?.hasPrefix("#") == true {
                        Image(systemName: "checkmark")
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityAddTraits(selection?.hasPrefix("#") == true ? .isSelected : [])
        }
    }

    private func swatchButton(_ value: String?, title: String, color: Color?) -> some View {
        let selected = selection == value
        return Button {
            selection = value
        } label: {
            Circle()
                .fill(color ?? .clear)
                .overlay { Circle().strokeBorder(Color.primary.opacity(selected ? 0.85 : 0.35), lineWidth: selected ? 2 : 1) }
                .overlay {
                    if color != nil && selected {
                        Image(systemName: "checkmark")
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                    } else if color == nil {
                        Image(systemName: selected ? "checkmark" : "slash.circle")
                            .font(.caption.bold())
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 26, height: 26)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
