import SwiftUI

struct FloatingToolbar: View {
    let engine: CanvasEngine
    let onPickImage: () -> Void
    @AppStorage(ToolbarEdge.key) private var edge: ToolbarEdge = .bottom

    var body: some View {
        // The full bar when it fits, otherwise (Split View, small iPads) a bar that scrolls.
        ViewThatFits(in: edge.isColumn ? .vertical : .horizontal) {
            tools
            ScrollView(edge.isColumn ? .vertical : .horizontal, showsIndicators: false) { tools }
        }
        .fixedSize(horizontal: edge.isColumn, vertical: !edge.isColumn)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .floatingCard(cornerRadius: 22)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("floatingToolbar")
    }

    private var tools: some View {
        let layout = edge.isColumn ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ForEach(BoardTool.paletteTools) { tool in
                toolButton(tool)
                if tool == .eraser || tool == .diamond {
                    divider
                }
            }
            toolButton(.image, isActive: false, action: onPickImage)
            divider
            moveMenu
        }
        .padding(edge.isColumn ? 6 : 8)
    }

    private var buttonSize: CGFloat { edge.isColumn ? 38 : 42 }

    private var moveMenu: some View {
        Menu {
            Picker("Move toolbar", selection: $edge) {
                ForEach(ToolbarEdge.allCases) { option in
                    Label(option.title, systemImage: option.symbolName).tag(option)
                }
            }
        } label: {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Move toolbar")
    }

    private func toolButton(_ tool: BoardTool, isActive: Bool? = nil, action: (() -> Void)? = nil) -> some View {
        let active = isActive ?? (engine.activeTool == tool)
        return Button {
            if let action {
                action()
            } else {
                engine.setTool(tool)
            }
        } label: {
            Image(systemName: tool.symbolName)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(active ? Color.accent : Color.textPrimary)
                .frame(width: buttonSize, height: buttonSize)
                .background(active ? Color.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.panelBorder)
            .frame(width: edge.isColumn ? 24 : 1, height: edge.isColumn ? 1 : 24)
            .padding(edge.isColumn ? .vertical : .horizontal, 3)
    }
}
