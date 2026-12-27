import SwiftUI
import UIKit

enum StructuredModalTarget: Identifiable {
    case table(UUID)
    case kpi(UUID)
    case chart(UUID)

    var id: String {
        switch self {
        case .table(let uuid): return "table-\(uuid)"
        case .kpi(let uuid): return "kpi-\(uuid)"
        case .chart(let uuid): return "chart-\(uuid)"
        }
    }
}

// MARK: - Financial Table Editor

struct TableEditorSheet: View {
    let engine: CanvasEngine
    let elementID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var data: TableData = .defaultFinancial()

    var body: some View {
        NavigationStack {
            Form {
                Section("Table Title & Summary") {
                    TextField("Title", text: $data.title)
                    Picker("Footer Calculation", selection: $data.summaryMode) {
                        ForEach(TableData.SummaryMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }

                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(data.headers.indices, id: \.self) { col in
                                    TextField("Header", text: Binding(
                                        get: { data.headers[col] },
                                        set: { data.headers[col] = $0 }
                                    ))
                                    .font(Theme.uiFont(14, weight: .bold))
                                    .padding(8)
                                    .frame(width: 150)
                                    .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                                }
                            }

                            ForEach(data.rows.indices, id: \.self) { row in
                                HStack(spacing: 8) {
                                    ForEach(data.headers.indices, id: \.self) { col in
                                        TextField("0", text: Binding(
                                            get: { col < data.rows[row].count ? data.rows[row][col] : "" },
                                            set: { newValue in
                                                while data.rows[row].count <= col { data.rows[row].append("") }
                                                data.rows[row][col] = newValue
                                            }
                                        ))
                                        .font(Theme.uiFont(14))
                                        .padding(8)
                                        .frame(width: 150)
                                        .background(Color.controlFill, in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    if data.rows.count > 1 {
                                        Button(role: .destructive) {
                                            data.rows.remove(at: row)
                                        } label: {
                                            Image(systemName: "minus.circle.fill")
                                                .foregroundStyle(Color.danger)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    HStack(spacing: 12) {
                        Button {
                            data.rows.append(Array(repeating: "", count: max(data.headers.count, 1)))
                        } label: {
                            Label("Add Row", systemImage: "plus")
                        }
                        if data.headers.count < 6 {
                            Button {
                                data.headers.append("Col \(data.headers.count + 1)")
                                for r in data.rows.indices { data.rows[r].append("") }
                            } label: {
                                Label("Add Column", systemImage: "rectangle.split.3x1")
                            }
                        }
                        if data.headers.count > 2 {
                            Button(role: .destructive) {
                                data.headers.removeLast()
                                for r in data.rows.indices where !data.rows[r].isEmpty {
                                    data.rows[r].removeLast()
                                }
                            } label: {
                                Label("Remove Col", systemImage: "trash")
                            }
                        }
                    }
                    .font(Theme.uiFont(13, weight: .semibold))
                } header: {
                    Text("Cells (Tip: start with = for formulas like =2500*12)")
                }

                if data.summaryMode != .none {
                    Section("Calculated Preview") {
                        let summary = data.summaryValues()
                        HStack {
                            Text(summary.first ?? "")
                                .font(Theme.uiFont(14, weight: .bold))
                            Spacer()
                            Text(summary.dropFirst().joined(separator: "   |   "))
                                .font(Theme.uiFont(14, weight: .bold).monospacedDigit())
                                .foregroundStyle(Color.accent)
                        }
                    }
                }

                Section("Visualize on Board") {
                    HStack(spacing: 12) {
                        Button {
                            save()
                            _ = engine.addChartFromTable(elementID, kind: .bar)
                            dismiss()
                        } label: {
                            Label("Create Bar Chart", systemImage: "chart.bar.fill")
                        }
                        Button {
                            save()
                            _ = engine.addChartFromTable(elementID, kind: .donut)
                            dismiss()
                        } label: {
                            Label("Create Donut Chart", systemImage: "chart.pie.fill")
                        }
                    }
                }
            }
            .navigationTitle("Edit Financial Table")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            if let existing = engine.element(elementID)?.tableData {
                data = existing
            }
        }
    }

    private func save() {
        engine.updateTable(elementID, data: data)
    }
}

// MARK: - KPI Card Editor

struct KPIEditorSheet: View {
    let engine: CanvasEngine
    let elementID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var data: KPIData = .defaultMetric()

    var body: some View {
        NavigationStack {
            Form {
                Section("Metric") {
                    TextField("Metric Title (e.g. صافي الربح)", text: $data.title)
                    TextField("Primary Value (e.g. 24,500 or =1200*12)", text: $data.value)
                }
                Section("Indicator Badge") {
                    TextField("Delta / Note (e.g. +18% نمو)", text: $data.delta)
                    Toggle("Positive / Healthy Trend (Green)", isOn: $data.isPositive)
                }
            }
            .navigationTitle("Edit KPI Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var finalData = data
                        let trimmed = finalData.value.trimmingCharacters(in: .whitespaces)
                        if trimmed.hasPrefix("="), let val = MathEvaluator.evaluate(String(trimmed.dropFirst())) {
                            finalData.value = MathEvaluator.format(val)
                        }
                        engine.updateKPI(elementID, data: finalData)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            if let existing = engine.element(elementID)?.kpiData {
                data = existing
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Vector Chart Editor

struct ChartEditorSheet: View {
    let engine: CanvasEngine
    let elementID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var kind: ChartData.ChartKind = .bar
    @State private var title: String = "Chart"
    @State private var items: [(label: String, valueText: String)] = [
        ("الإيرادات", "25000"),
        ("التشغيل", "6500"),
        ("التسويق", "8000"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Chart Style") {
                    TextField("Title", text: $title)
                    Picker("Type", selection: $kind) {
                        ForEach(ChartData.ChartKind.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Series") {
                    ForEach(items.indices, id: \.self) { index in
                        HStack(spacing: 10) {
                            TextField("Label", text: Binding(
                                get: { items[index].label },
                                set: { items[index].label = $0 }
                            ))
                            Divider()
                            TextField("Value", text: Binding(
                                get: { items[index].valueText },
                                set: { items[index].valueText = $0 }
                            ))
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            if items.count > 1 {
                                Button(role: .destructive) {
                                    items.remove(at: index)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(Color.danger)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Button {
                        items.append(("Item \(items.count + 1)", "100"))
                    } label: {
                        Label("Add Data Point", systemImage: "plus")
                    }
                }
            }
            .navigationTitle("Edit Chart")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let labels = items.map { $0.label.isEmpty ? "—" : $0.label }
                        let values = items.map { TableData.numericValue(of: $0.valueText) ?? 0 }
                        engine.updateChart(elementID, data: ChartData(kind: kind, title: title, labels: labels, values: values))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            if let existing = engine.element(elementID)?.chartData {
                kind = existing.kind
                title = existing.title
                let count = min(existing.labels.count, existing.values.count)
                if count > 0 {
                    items = (0..<count).map { (existing.labels[$0], MathEvaluator.format(existing.values[$0])) }
                }
            }
        }
    }
}

// MARK: - Crash & Hang Diagnostics Viewer

struct DiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    private var diagnostics = CrashDiagnostics.shared

    var body: some View {
        NavigationStack {
            Group {
                if diagnostics.reports.isEmpty {
                    ContentUnavailableView(
                        "No Crashes or Hangs Recorded",
                        systemImage: "checkmark.shield",
                        description: Text("MetricKit monitors crashes, hangs and memory exceptions in the background. Any captured report will appear here ready to send to GitHub.")
                    )
                } else {
                    List {
                        ForEach(diagnostics.reports) { report in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(report.kind)
                                        .font(Theme.uiFont(15, weight: .bold))
                                        .foregroundStyle(Color.danger)
                                    Spacer()
                                    Text(report.timestamp.formatted(date: .abbreviated, time: .shortened))
                                        .font(Theme.uiFont(12))
                                        .foregroundStyle(Color.textSecondary)
                                }
                                Text(report.summary)
                                    .font(Theme.uiFont(13, weight: .medium))
                                Text(String(report.details.prefix(260)))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.textSecondary)
                                    .lineLimit(5)

                                HStack(spacing: 12) {
                                    if let url = diagnostics.githubIssueURL(for: report) {
                                        Button {
                                            openURL(url)
                                        } label: {
                                            Label("Report on GitHub", systemImage: "ladybug")
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                    Button {
                                        UIPasteboard.general.string = report.details
                                    } label: {
                                        Label("Copy Log", systemImage: "doc.on.doc")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                .padding(.top, 4)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Crash & Hang Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if !diagnostics.reports.isEmpty {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("Clear All", role: .destructive) {
                            diagnostics.clearAll()
                        }
                    }
                }
            }
        }
        .onAppear {
            diagnostics.markAllRead()
        }
    }
}
