import SwiftUI
import UIKit

/// Small caps heading used inside the floating panels.
struct PanelLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text.uppercased())
            .font(Theme.uiFont(11, weight: .bold))
            .tracking(0.9)
            .foregroundStyle(Color.textSecondary)
            .lineLimit(1)
    }
}

/// Color choice: a square with every shade of one hue, a rainbow strip for the hue, and the colors
/// used most often.
struct ColorSection: View {
    let slot: ColorUsageStore.Slot
    let selected: RGBAColor
    /// Keeps the square and strip folded away behind a button, for panels with a lot in them.
    var startsFolded = false
    /// Called for a finished choice, such as tapping a swatch.
    let onPick: (RGBAColor) -> Void
    /// Called continuously while dragging in the square or the strip.
    let onDrag: (RGBAColor) -> Void
    /// Called with `true` when such a drag begins and `false` when it ends.
    var onDragging: (Bool) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @State private var isUnfolded = false
    // Kept while the panel is open so the swatches do not jump around between strokes.
    @State private var swatches: [RGBAColor] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !startsFolded || isUnfolded {
                SpectrumPicker(
                    color: selected.adapted(forDarkMode: colorScheme == .dark),
                    onDrag: onDrag,
                    onDragging: onDragging
                )
            }
            swatchRow
        }
        .onAppear(perform: reload)
        .onChange(of: slot) { reload() }
    }

    private func reload() {
        swatches = ColorUsageStore.shared.mostUsed(slot, limit: startsFolded ? 5 : 6)
    }

    private var swatchRow: some View {
        HStack(spacing: 0) {
            ForEach(swatches, id: \.self) { color in
                let isSelected = selected == color
                Button {
                    onPick(color)
                } label: {
                    Circle()
                        .fill(color.adapted(forDarkMode: colorScheme == .dark).color)
                        .frame(width: 21, height: 21)
                        .overlay(Circle().stroke(Color.textSecondary.opacity(0.35), lineWidth: 1))
                        .padding(2.5)
                        .overlay(Circle().stroke(isSelected ? Color.accent : Color.clear, lineWidth: 2))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Color \(color.hexString)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            if startsFolded {
                Button {
                    isUnfolded.toggle()
                } label: {
                    Circle()
                        .fill(AngularGradient(colors: SpectrumPicker.rainbow, center: .center))
                        .frame(width: 21, height: 21)
                        .padding(2.5)
                        .overlay(Circle().stroke(isUnfolded ? Color.accent : Color.clear, lineWidth: 2))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Any color")
            }
        }
    }
}

/// The shade square and the hue strip. Works on the color as it looks on the current paper, so the
/// knobs start from what the user sees.
private struct SpectrumPicker: View {
    static let rainbow: [Color] = stride(from: 0.0, through: 1.0, by: 1.0 / 6).map {
        Color(hue: $0, saturation: 1, brightness: 1)
    }

    let color: RGBAColor
    let onDrag: (RGBAColor) -> Void
    let onDragging: (Bool) -> Void

    /// Kept separately from the color: black, white and gray have no hue of their own, and the strip
    /// must not jump back to red when the square passes over them.
    @State private var hue: CGFloat = 0
    @State private var saturation: CGFloat = 0
    @State private var brightness: CGFloat = 0
    @State private var isDragging = false

    private var mixed: RGBAColor {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
            .getRed(&red, green: &green, blue: &blue, alpha: nil)
        return RGBAColor(red: Double(red), green: Double(green), blue: Double(blue), exact: true).rounded
    }

    var body: some View {
        VStack(spacing: 10) {
            square
            strip
        }
        .onAppear(perform: follow)
        .onChange(of: color) { follow() }
    }

    private var square: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Rectangle().fill(Color(hue: hue, saturation: 1, brightness: 1))
                LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topLeading) {
                knob(mixed.color).offset(x: saturation * size.width - 9, y: (1 - brightness) * size.height - 9)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(dragging { point in
                saturation = share(point.x, of: size.width)
                brightness = 1 - share(point.y, of: size.height)
            })
        }
        .frame(height: 104)
        .accessibilityElement()
        .accessibilityLabel("Shade")
        .accessibilityValue(color.hexString)
        .accessibilityIdentifier("colorSquare")
    }

    private var strip: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            LinearGradient(colors: Self.rainbow, startPoint: .leading, endPoint: .trailing)
                .clipShape(Capsule())
                .frame(height: 12)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .leading) {
                    knob(Color(hue: hue, saturation: 1, brightness: 1)).offset(x: hue * width - 9)
                }
                .contentShape(Rectangle())
                .highPriorityGesture(dragging { point in
                    // The end of the strip is red again; stop just before it so the knob stays put.
                    hue = min(share(point.x, of: width), 0.999)
                    // On black, white or gray a new hue alone would change nothing.
                    if saturation < 0.05 || brightness < 0.05 {
                        saturation = 1
                        brightness = max(brightness, 0.85)
                    }
                })
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityLabel("Hue")
        .accessibilityIdentifier("hueStrip")
    }

    private func knob(_ fill: Color) -> some View {
        Circle()
            .fill(fill)
            .overlay(Circle().stroke(.white, lineWidth: 2.5))
            .overlay(Circle().stroke(.black.opacity(0.25), lineWidth: 0.5))
            .frame(width: 18, height: 18)
            .allowsHitTesting(false)
    }

    private func share(_ value: CGFloat, of length: CGFloat) -> CGFloat {
        length > 0 ? min(max(value / length, 0), 1) : 0
    }

    private func dragging(_ move: @escaping (CGPoint) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    onDragging(true)
                }
                move(value.location)
                onDrag(mixed)
            }
            .onEnded { _ in
                isDragging = false
                onDragging(false)
            }
    }

    /// Moves the knobs to a color chosen somewhere else, such as a swatch.
    private func follow() {
        guard !isDragging, color.hexString != mixed.hexString else { return }
        var newHue: CGFloat = 0
        var newSaturation: CGFloat = 0
        var newBrightness: CGFloat = 0
        color.uiColor.getHue(&newHue, saturation: &newSaturation, brightness: &newBrightness, alpha: nil)
        if newSaturation > 0.01, newBrightness > 0.01 { hue = newHue }
        saturation = newSaturation
        brightness = newBrightness
    }
}

/// Stroke width slider.
struct ThicknessSection: View {
    var title = "Thickness"
    let width: CGFloat
    let range: ClosedRange<CGFloat>
    let onChange: (CGFloat) -> Void
    var onDragging: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lineweight")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { min(max(width, range.lowerBound), range.upperBound) },
                    set: { onChange($0.rounded()) }
                ),
                in: range,
                onEditingChanged: onDragging
            )
            .tint(.accent)
            .accessibilityLabel(title)
            Text(verbatim: "\(Int(width.rounded()))")
                .font(Theme.uiFont(12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.textSecondary)
                .frame(width: 20, alignment: .trailing)
                .accessibilityIdentifier("thicknessValue")
        }
    }
}
