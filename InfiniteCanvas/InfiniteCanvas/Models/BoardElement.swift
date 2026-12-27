import CoreGraphics
import Foundation

enum ElementKind: String, Codable, CaseIterable {
    case stroke
    case rectangle
    case ellipse
    case triangle
    case diamond
    case arrow
    case line
    case text
    case image
    case stickyNote
    case frame
    case table
    case kpiCard
    case chart
    case studyTape
}

struct TableData: Codable, Equatable, Hashable {
    enum SummaryMode: String, Codable, CaseIterable, Identifiable {
        case none
        case sum
        case netFirstMinusRest
        case average

        var id: String { rawValue }

        var title: String {
            switch self {
            case .none: return "None"
            case .sum: return "Sum (المجموع)"
            case .netFirstMinusRest: return "Net (الصافي)"
            case .average: return "Average (المتوسط)"
            }
        }

        var rowLabel: String {
            switch self {
            case .none: return ""
            case .sum: return "Total / المجموع"
            case .netFirstMinusRest: return "Net / الصافي"
            case .average: return "Average / المتوسط"
            }
        }
    }

    var title: String
    var headers: [String]
    var rows: [[String]]
    var summaryMode: SummaryMode

    static func defaultFinancial() -> TableData {
        TableData(
            title: "Financial Plan / الجدول المالي",
            headers: ["البند", "الشهري", "السنوي"],
            rows: [
                ["الإيرادات المتوقعة", "25,000", "=25000*12"],
                ["إيجار وتشغيل", "-6,500", "=-6500*12"],
                ["رواتب وتسويق", "-8,000", "=-8000*12"],
            ],
            summaryMode: .sum
        )
    }

    /// Evaluates a cell: formulas starting with `=` are evaluated via `MathEvaluator`.
    static func displayText(for rawCell: String) -> String {
        let trimmed = rawCell.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("="), let value = MathEvaluator.evaluate(String(trimmed.dropFirst())) {
            return MathEvaluator.format(value)
        }
        return rawCell
    }

    /// Parses a numeric value from a raw cell (or formula), stripping currency symbols and commas.
    static func numericValue(of rawCell: String) -> Double? {
        let trimmed = rawCell.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("=") {
            return MathEvaluator.evaluate(String(trimmed.dropFirst()))
        }
        // Strip non-math currency labels while keeping digits, signs, dots and percent.
        let allowed = CharacterSet(charactersIn: "0123456789٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹.,٫٬،+-")
        let filtered = String(trimmed.unicodeScalars.filter { allowed.contains($0) })
            .trimmingCharacters(in: .whitespaces)
        guard !filtered.isEmpty, filtered != "+", filtered != "-", filtered != "." else { return nil }
        return MathEvaluator.evaluate(filtered)
    }

    /// Computes summary values for each column according to `summaryMode`.
    func summaryValues() -> [String] {
        guard summaryMode != .none, !headers.isEmpty else { return [] }
        return headers.indices.map { col in
            if col == 0 { return summaryMode.rowLabel }
            let numbers: [Double] = rows.compactMap { row in
                guard col < row.count else { return nil }
                return Self.numericValue(of: row[col])
            }
            guard !numbers.isEmpty else { return "—" }
            let result: Double
            switch summaryMode {
            case .none:
                return ""
            case .sum:
                result = numbers.reduce(0, +)
            case .netFirstMinusRest:
                result = numbers[0] - numbers.dropFirst().reduce(0, +)
            case .average:
                result = numbers.reduce(0, +) / Double(numbers.count)
            }
            return MathEvaluator.format(result)
        }
    }

    /// Extracts `(label, positiveMagnitude)` pairs from row labels and the last numeric column for charting.
    func chartSeries() -> (labels: [String], values: [Double]) {
        guard headers.count >= 2 else { return ([], []) }
        // Pick the last column that has numeric entries.
        let numericCol = (1..<headers.count).reversed().first { col in
            rows.contains { col < $0.count && Self.numericValue(of: $0[col]) != nil }
        } ?? 1

        var labels: [String] = []
        var values: [Double] = []
        for row in rows {
            let label = row.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard numericCol < row.count, let val = Self.numericValue(of: row[numericCol]) else { continue }
            labels.append(label.isEmpty ? "Item \(labels.count + 1)" : label)
            values.append(abs(val))
        }
        return (labels, values)
    }
}

struct KPIData: Codable, Equatable, Hashable {
    var title: String
    var value: String
    var delta: String
    var isPositive: Bool

    static func defaultMetric() -> KPIData {
        KPIData(title: "صافي الربح الشهري", value: "10,500", delta: "+24% هامش ربح", isPositive: true)
    }
}

struct ChartData: Codable, Equatable, Hashable {
    enum ChartKind: String, Codable, CaseIterable, Identifiable {
        case bar
        case donut

        var id: String { rawValue }
        var title: String { self == .bar ? "Bar Chart" : "Donut Chart" }
    }

    var kind: ChartKind
    var title: String
    var labels: [String]
    var values: [Double]
}

struct InkPoint: Codable, Hashable {
    var x: CGFloat
    var y: CGFloat
    /// Width multiplier. Pen strokes carry Apple Pencil pressure here; shapes and highlighters use 1.
    var pressure: CGFloat

    init(x: CGFloat, y: CGFloat, pressure: CGFloat = 1) {
        self.x = x
        self.y = y
        self.pressure = pressure
    }

    init(_ point: CGPoint, pressure: CGFloat = 1) {
        self.init(x: point.x, y: point.y, pressure: pressure)
    }

    var point: CGPoint { CGPoint(x: x, y: y) }
}

struct ElementStyle: Codable, Hashable {
    var stroke: RGBAColor
    var fill: RGBAColor?
    var strokeWidth: CGFloat
    var opacity: Double
    var fontSize: CGFloat
    var isHighlighter: Bool
    var fontStyle: BoardFontStyle?

    static func pen(color: RGBAColor, width: CGFloat) -> ElementStyle {
        ElementStyle(stroke: color, fill: nil, strokeWidth: width, opacity: 1, fontSize: 28, isHighlighter: false, fontStyle: nil)
    }

    static func highlighter(color: RGBAColor, width: CGFloat) -> ElementStyle {
        ElementStyle(stroke: color, fill: nil, strokeWidth: width, opacity: 1, fontSize: 28, isHighlighter: true, fontStyle: nil)
    }

    static func shape(stroke: RGBAColor, fill: RGBAColor?, width: CGFloat) -> ElementStyle {
        ElementStyle(stroke: stroke, fill: fill, strokeWidth: width, opacity: 1, fontSize: 28, isHighlighter: false, fontStyle: nil)
    }

    static func text(color: RGBAColor, fontSize: CGFloat, fontStyle: BoardFontStyle? = nil) -> ElementStyle {
        ElementStyle(stroke: color, fill: nil, strokeWidth: 2, opacity: 1, fontSize: fontSize, isHighlighter: false, fontStyle: fontStyle)
    }

    static func sticky(fill: RGBAColor = Palette.fillYellow, text: RGBAColor = Palette.ink, fontSize: CGFloat = 22, fontStyle: BoardFontStyle? = nil) -> ElementStyle {
        ElementStyle(stroke: text, fill: fill, strokeWidth: 1.5, opacity: 1, fontSize: fontSize, isHighlighter: false, fontStyle: fontStyle)
    }
}

/// A single drawable object on the board.
///
/// `frame` is the element's unrotated bounding box in world coordinates and its content is stored in
/// local coordinates from `(0, 0)` to `(frame.width, frame.height)`. `rotation` turns the box around
/// its center, which keeps moving, resizing and rotating independent from the content itself.
struct BoardElement: Identifiable, Equatable {
    var id: UUID
    var kind: ElementKind
    var frame: CGRect
    var rotation: CGFloat
    var style: ElementStyle
    /// Freehand strokes and line/arrow endpoints, in local coordinates.
    var points: [InkPoint]
    var text: String
    var imageID: UUID?
    var groupID: UUID?
    /// The board zoom at which this element would look normal-sized.
    var naturalZoom: CGFloat?
    /// Locked elements stay pinned in the background and ignore marquee/eraser gestures.
    var isLocked: Bool
    /// Connected element IDs for smart arrows/connectors.
    var startTargetID: UUID?
    var endTargetID: UUID?
    /// Structured payloads for financial tables, KPI cards and vector charts.
    var tableData: TableData?
    var kpiData: KPIData?
    var chartData: ChartData?

    init(
        id: UUID = UUID(),
        kind: ElementKind,
        frame: CGRect,
        rotation: CGFloat = 0,
        style: ElementStyle,
        points: [InkPoint] = [],
        text: String = "",
        imageID: UUID? = nil,
        groupID: UUID? = nil,
        naturalZoom: CGFloat? = nil,
        isLocked: Bool = false,
        startTargetID: UUID? = nil,
        endTargetID: UUID? = nil,
        tableData: TableData? = nil,
        kpiData: KPIData? = nil,
        chartData: ChartData? = nil
    ) {
        self.id = id
        self.kind = kind
        self.frame = frame
        self.rotation = rotation
        self.style = style
        self.points = points
        self.text = text
        self.imageID = imageID
        self.groupID = groupID
        self.naturalZoom = naturalZoom
        self.isLocked = isLocked
        self.startTargetID = startTargetID
        self.endTargetID = endTargetID
        self.tableData = tableData
        self.kpiData = kpiData
        self.chartData = chartData
    }

    var center: CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }

    var localRect: CGRect {
        CGRect(origin: .zero, size: frame.size)
    }

    var supportsCornerResize: Bool {
        !isLocked
    }

    var isHighlighterStroke: Bool {
        kind == .stroke && style.isHighlighter
    }

    var isPenStroke: Bool {
        kind == .stroke && !style.isHighlighter
    }

    var isShape: Bool {
        switch kind {
        case .rectangle, .ellipse, .triangle, .diamond: return true
        default: return false
        }
    }

    var isConnectorTarget: Bool {
        switch kind {
        case .rectangle, .ellipse, .triangle, .diamond, .stickyNote, .table, .kpiCard, .chart, .image:
            return true
        default:
            return false
        }
    }

    var supportsInlineTextEditing: Bool {
        kind == .text || kind == .stickyNote || kind == .frame || kind == .arrow || kind == .line
    }

    /// Plain text representation used by global search indexing.
    var searchableText: String {
        var parts: [String] = []
        if !text.isEmpty { parts.append(text) }
        if let tableData {
            parts.append(tableData.title)
            parts.append(contentsOf: tableData.headers)
            for row in tableData.rows { parts.append(contentsOf: row) }
        }
        if let kpiData {
            parts.append(kpiData.title)
            parts.append(kpiData.value)
            parts.append(kpiData.delta)
        }
        if let chartData {
            parts.append(chartData.title)
            parts.append(contentsOf: chartData.labels)
        }
        return parts.joined(separator: " ")
    }
}

// MARK: Saving

extension BoardElement: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, frame, rotation, style, text, imageID, groupID, naturalZoom
        case isLocked, startTargetID, endTargetID, tableData, kpiData, chartData
        case points
        case packedPoints
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let points: [InkPoint]
        if let packed = try values.decodeIfPresent(Data.self, forKey: .packedPoints) {
            points = Self.unpack(packed)
        } else {
            points = try values.decodeIfPresent([InkPoint].self, forKey: .points) ?? []
        }
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            kind: try values.decode(ElementKind.self, forKey: .kind),
            frame: try values.decode(CGRect.self, forKey: .frame),
            rotation: try values.decode(CGFloat.self, forKey: .rotation),
            style: try values.decode(ElementStyle.self, forKey: .style),
            points: points,
            text: try values.decode(String.self, forKey: .text),
            imageID: try values.decodeIfPresent(UUID.self, forKey: .imageID),
            groupID: try values.decodeIfPresent(UUID.self, forKey: .groupID),
            naturalZoom: try values.decodeIfPresent(CGFloat.self, forKey: .naturalZoom),
            isLocked: try values.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false,
            startTargetID: try values.decodeIfPresent(UUID.self, forKey: .startTargetID),
            endTargetID: try values.decodeIfPresent(UUID.self, forKey: .endTargetID),
            tableData: try values.decodeIfPresent(TableData.self, forKey: .tableData),
            kpiData: try values.decodeIfPresent(KPIData.self, forKey: .kpiData),
            chartData: try values.decodeIfPresent(ChartData.self, forKey: .chartData)
        )
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(kind, forKey: .kind)
        try values.encode(frame, forKey: .frame)
        try values.encode(rotation, forKey: .rotation)
        try values.encode(style, forKey: .style)
        try values.encode(text, forKey: .text)
        try values.encodeIfPresent(imageID, forKey: .imageID)
        try values.encodeIfPresent(groupID, forKey: .groupID)
        try values.encodeIfPresent(naturalZoom, forKey: .naturalZoom)
        if isLocked {
            try values.encode(true, forKey: .isLocked)
        }
        try values.encodeIfPresent(startTargetID, forKey: .startTargetID)
        try values.encodeIfPresent(endTargetID, forKey: .endTargetID)
        try values.encodeIfPresent(tableData, forKey: .tableData)
        try values.encodeIfPresent(kpiData, forKey: .kpiData)
        try values.encodeIfPresent(chartData, forKey: .chartData)
        try values.encode(Self.pack(points), forKey: .packedPoints)
    }

    private static func pack(_ points: [InkPoint]) -> Data {
        var numbers: [Float] = []
        numbers.reserveCapacity(points.count * 3)
        for point in points {
            numbers.append(Float(point.x))
            numbers.append(Float(point.y))
            numbers.append(Float(point.pressure))
        }
        return numbers.withUnsafeBytes { Data($0) }
    }

    private static func unpack(_ data: Data) -> [InkPoint] {
        var numbers = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.size)
        _ = numbers.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return stride(from: 0, to: numbers.count - 2, by: 3).map { index in
            InkPoint(
                x: CGFloat(numbers[index]),
                y: CGFloat(numbers[index + 1]),
                pressure: CGFloat(numbers[index + 2])
            )
        }
    }
}
