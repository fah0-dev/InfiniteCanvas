import SwiftUI

/// Asks for up to three functions and inserts a coordinate plane with their curves.
struct GraphSheet: View {
    let engine: CanvasEngine

    @Environment(\.dismiss) private var dismiss
    @State private var inputs = ["", "", ""]
    @State private var range = 10
    @State private var invalid: Set<Int> = []
    @FocusState private var focused: Int?
    @State private var lastFocused = 0

    private let names = ["f(x)", "g(x)", "h(x)"]
    private let colors = [Palette.blue, Palette.red, Palette.green]
    private let symbols = ["x", "^", "²", "√(", "∛(", "|", "(", ")", "e^", "ln(", "log(", "π"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(names.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: "\(names[index]) =")
                                    .foregroundStyle(colors[index].color)
                                    .fontWeight(.semibold)
                                TextField("", text: $inputs[index])
                                    .focused($focused, equals: index)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.asciiCapable)
                                    .accessibilityLabel(names[index])
                            }
                            if invalid.contains(index) {
                                Text("ما فهمت الدالة. مثال: x^2 - 3 أو √(x+1) أو 2^x")
                                    .font(.footnote)
                                    .foregroundStyle(Color.danger)
                            }
                        }
                        .environment(\.layoutDirection, .leftToRight)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(symbols, id: \.self) { symbol in
                                Button {
                                    inputs[lastFocused] += symbol
                                } label: {
                                    Text(verbatim: symbol).frame(minWidth: 28)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                } footer: {
                    Text("اترك الخانات فاضية لإضافة محاور فقط. بعد ما تحط الرسمة في مكانها اضغط Lock عشان الممحاة ما تمسحها.")
                }

                Section {
                    Picker("المدى", selection: $range) {
                        ForEach([5, 10, 20], id: \.self) { value in
                            Text(verbatim: "±\(value)").tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle("رسم بياني")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("إضافة", action: insert)
                }
            }
            .onChange(of: focused) { _, value in
                if let value { lastFocused = value }
            }
            .onChange(of: inputs) { _, _ in
                invalid = []
            }
        }
    }

    private func insert() {
        var curves: [GraphBuilder.Curve] = []
        var failed: Set<Int> = []
        for (index, input) in inputs.enumerated() {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let function = FunctionPlot.compile(text) else {
                failed.insert(index)
                continue
            }
            let body = text.split(separator: "=").last.map(String.init) ?? text
            curves.append(GraphBuilder.Curve(
                label: "\(names[index]) = \(body.trimmingCharacters(in: .whitespaces))",
                function: function,
                color: colors[index]
            ))
        }
        invalid = failed
        guard failed.isEmpty else { return }
        engine.addGraph(range: range, curves: curves)
        dismiss()
    }
}
