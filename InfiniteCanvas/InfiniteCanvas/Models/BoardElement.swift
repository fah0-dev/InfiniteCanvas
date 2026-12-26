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

    static func pen(color: RGBAColor, width: CGFloat) -> ElementStyle {
        ElementStyle(stroke: color, fill: nil, strokeWidth: width, opacity: 1, fontSize: 28, isHighlighter: false)
    }

    static func highlighter(color: RGBAColor, width: CGFloat) -> ElementStyle {
        ElementStyle(stroke: color, fill: nil, strokeWidth: width, opacity: 1, fontSize: 28, isHighlighter: true)
    }

    static func shape(stroke: RGBAColor, fill: RGBAColor?, width: CGFloat) -> ElementStyle {
        ElementStyle(stroke: stroke, fill: fill, strokeWidth: width, opacity: 1, fontSize: 28, isHighlighter: false)
    }

    static func text(color: RGBAColor, fontSize: CGFloat) -> ElementStyle {
        ElementStyle(stroke: color, fill: nil, strokeWidth: 2, opacity: 1, fontSize: fontSize, isHighlighter: false)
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
    /// The board zoom at which this element would look normal-sized: the zoom it was drawn at,
    /// adjusted whenever it is rescaled. `nil` for elements saved before this was tracked.
    var naturalZoom: CGFloat?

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
        naturalZoom: CGFloat? = nil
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
    }

    var center: CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }

    var localRect: CGRect {
        CGRect(origin: .zero, size: frame.size)
    }

    var supportsCornerResize: Bool {
        kind != .text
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
}

// MARK: Saving

/// Points are saved as packed 32-bit numbers. Written out as text they made board files several times
/// larger and slow to save and open. Boards saved before that are still read.
extension BoardElement: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, frame, rotation, style, text, imageID, groupID, naturalZoom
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
            naturalZoom: try values.decodeIfPresent(CGFloat.self, forKey: .naturalZoom)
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
