import SwiftUI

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
    }
}

/// Color choice with two modes: the colors used most often, or any color mixed from RGB values.
struct ColorSection: View {
    enum Mode: String {
        case mostUsed
        case rgb
    }

    let title: String
    let slot: ColorUsageStore.Slot
    let selected: RGBAColor
    /// Called for a finished choice, such as tapping a swatch or typing a value.
    let onPick: (RGBAColor) -> Void
    /// Called continuously while an RGB slider is dragged.
    let onDrag: (RGBAColor) -> Void
    /// Called with `true` when a slider drag begins and `false` when it ends.
    var onDragging: (Bool) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("colorMode") private var mode: Mode = .mostUsed
    // Kept while the panel is open so the swatches do not jump around between strokes.
    @State private var swatches: [RGBAColor] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelLabel(title)
            Picker(title, selection: $mode) {
                Text("Most used").tag(Mode.mostUsed)
                Text("RGB").tag(Mode.rgb)
            }
            .pickerStyle(.segmented)

            switch mode {
            case .mostUsed: swatchRow
            case .rgb: rgbSliders
            }
        }
        .onAppear(perform: reload)
        .onChange(of: slot) { reload() }
        .onChange(of: mode) { reload() }
    }

    private func reload() {
        swatches = ColorUsageStore.shared.mostUsed(slot, limit: 6)
    }

    private var swatchRow: some View {
        HStack(spacing: 6) {
            ForEach(swatches, id: \.self) { color in
                let isSelected = selected == color
                Button {
                    onPick(color)
                } label: {
                    Circle()
                        .fill(shown(color))
                        .frame(width: 26, height: 26)
                        .overlay(Circle().stroke(Color.textSecondary.opacity(0.35), lineWidth: 1))
                        .padding(3)
                        .overlay(Circle().stroke(isSelected ? Color.accent : Color.clear, lineWidth: 2))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Color \(color.hexString)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var rgbSliders: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(shown(selected))
                    .frame(height: 26)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.textSecondary.opacity(0.35), lineWidth: 1)
                    )
                Text(displayed.hexString)
                    .font(Theme.uiFont(12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("rgbHex")
            }
            channel("R", .red, \.red)
            channel("G", .green, \.green)
            channel("B", .blue, \.blue)
        }
    }

    /// The color as it looks on the current paper, so the sliders start from what the user sees.
    private var displayed: RGBAColor {
        selected.adapted(forDarkMode: colorScheme == .dark)
    }

    private func shown(_ color: RGBAColor) -> Color {
        color.adapted(forDarkMode: colorScheme == .dark).color
    }

    private func channel(_ name: String, _ tint: Color, _ path: WritableKeyPath<RGBAColor, Double>) -> some View {
        let changed: (Double) -> RGBAColor = { value in
            var color = displayed.rounded
            color[keyPath: path] = min(max(value.rounded(), 0), 255) / 255
            color.exact = true
            return color
        }
        return HStack(spacing: 8) {
            Text(name)
                .font(Theme.uiFont(12, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 12)
            Slider(
                value: Binding(
                    get: { (displayed[keyPath: path] * 255).rounded() },
                    set: { onDrag(changed($0)) }
                ),
                in: 0...255,
                onEditingChanged: onDragging
            )
            .tint(tint)
            .accessibilityLabel("\(name) channel")
            NumberField(value: Int((displayed[keyPath: path] * 255).rounded())) { onPick(changed(Double($0))) }
                .accessibilityLabel("\(name) value")
        }
    }
}

/// A compact numeric field that reports its value once, when editing ends.
private struct NumberField: View {
    let value: Int
    let onCommit: (Int) -> Void

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("0", text: $draft)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.center)
            .font(Theme.uiFont(12, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.textPrimary)
            .frame(width: 38, height: 26)
            .background(Color.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .focused($isFocused)
            .onAppear { draft = String(value) }
            .onChange(of: value) { _, newValue in
                if !isFocused { draft = String(newValue) }
            }
            .onChange(of: isFocused) { _, focused in
                guard !focused else { return }
                // `Int` also reads Arabic-Indic digits once they are converted to Western ones.
                let western = draft.applyingTransform(.toLatin, reverse: false) ?? draft
                if let number = Int(western.trimmingCharacters(in: .whitespaces)), number != value {
                    onCommit(min(max(number, 0), 255))
                }
                draft = String(min(max(Int(western) ?? value, 0), 255))
            }
            .onSubmit { isFocused = false }
    }
}

/// Stroke width slider with a live sample of the line.
struct ThicknessSection: View {
    var title = "Thickness"
    let width: CGFloat
    let range: ClosedRange<CGFloat>
    let onChange: (CGFloat) -> Void
    var onDragging: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PanelLabel(title)
                Spacer()
                Text(verbatim: "\(Int(width.rounded()))")
                    .font(Theme.uiFont(12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("thicknessValue")
            }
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
            // Fixed height, so the slider never moves away from the finger while dragging.
            Capsule()
                .fill(Color.textPrimary.opacity(0.75))
                .frame(height: min(max(22 * width / range.upperBound, 1), 22))
                .frame(height: 22)
        }
    }
}
