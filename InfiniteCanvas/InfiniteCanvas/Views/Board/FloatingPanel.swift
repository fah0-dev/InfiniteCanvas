import SwiftUI

/// A small card that can be dragged anywhere on the board by its title, or shrunk to a round button
/// to keep it out of the way while writing. It fills the space it is given and places itself inside.
struct FloatingPanel<Content: View, Badge: View>: View {
    private let title: String
    /// Space the panel leaves free at first, for a tool bar on that side.
    private let startInsets: EdgeInsets
    private let content: Content
    private let badge: Badge

    /// Where the panel is, as a share of the way it can move in each direction; negative until it is
    /// first dragged. This way it stays on screen when the iPad turns or the window changes size.
    @AppStorage private var x: Double
    @AppStorage private var y: Double
    @AppStorage private var isHidden: Bool
    @State private var size: CGSize = .zero
    @State private var drag: CGSize = .zero

    private static var width: CGFloat { 204 }

    /// `id` keeps the place of each kind of panel separate.
    init(
        id: String,
        title: String,
        startInsets: EdgeInsets,
        @ViewBuilder content: () -> Content,
        @ViewBuilder badge: () -> Badge
    ) {
        self.title = title
        self.startInsets = startInsets
        self.content = content()
        self.badge = badge()
        _x = AppStorage(wrappedValue: -1, "panel.\(id).x")
        _y = AppStorage(wrappedValue: -1, "panel.\(id).y")
        _isHidden = AppStorage(wrappedValue: false, "panel.\(id).hidden")
    }

    var body: some View {
        GeometryReader { proxy in
            let corner = place(in: proxy.size)
            Group {
                if isHidden {
                    bubble(area: proxy.size)
                } else {
                    card(area: proxy.size)
                }
            }
            .background(GeometryReader { inner in
                Color.clear
                    .onAppear { size = inner.size }
                    .onChange(of: inner.size) { _, newSize in size = newSize }
            })
            .position(x: corner.x + size.width / 2, y: corner.y + size.height / 2)
            // Not measured yet, so not in the right place either.
            .opacity(size == .zero ? 0 : 1)
        }
    }

    // MARK: Place

    private func freeSpace(in area: CGSize) -> CGSize {
        CGSize(width: max(area.width - size.width, 0), height: max(area.height - size.height, 0))
    }

    /// The top left corner of the panel.
    private func place(in area: CGSize) -> CGPoint {
        let room = freeSpace(in: area)
        // Starts in the bottom left corner.
        let start = CGPoint(
            x: x < 0 ? min(startInsets.leading, room.width) : x * room.width,
            y: y < 0 ? max(room.height - startInsets.bottom, 0) : y * room.height
        )
        return CGPoint(
            x: min(max(start.x + drag.width, 0), room.width),
            y: min(max(start.y + drag.height, 0), room.height)
        )
    }

    private func dragging(in area: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { drag = $0.translation }
            .onEnded { _ in
                let end = place(in: area)
                let room = freeSpace(in: area)
                drag = .zero
                x = room.width > 0 ? end.x / room.width : 0
                y = room.height > 0 ? end.y / room.height : 0
            }
    }

    // MARK: Looks

    private func card(area: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.textSecondary.opacity(0.7))
                PanelLabel(title)
                Spacer(minLength: 0)
                Button { isHidden = true } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.textSecondary)
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide panel")
            }
            .padding(.leading, 12)
            .padding(.trailing, 2)
            .contentShape(Rectangle())
            .gesture(dragging(in: area))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("panelHandle")

            ViewThatFits(in: .vertical) {
                paddedContent
                ScrollView(showsIndicators: false) { paddedContent }
            }
        }
        .frame(width: Self.width)
        .floatingCard(cornerRadius: 18)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("floatingPanel")
    }

    private var paddedContent: some View {
        content
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .frame(width: Self.width, alignment: .leading)
    }

    private func bubble(area: CGSize) -> some View {
        Button { isHidden = false } label: {
            badge
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .floatingCard(cornerRadius: 22)
        .highPriorityGesture(dragging(in: area))
        .accessibilityLabel("Show panel")
    }
}

extension View {
    /// The background shared by everything that floats over the board. The shadow belongs to the flat
    /// shape only, which is much cheaper to draw than a shadow around every icon and label.
    func floatingCard(cornerRadius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.panel)
                .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 3)
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.panelBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}
