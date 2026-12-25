import SwiftUI

struct FloatingToolbar: View {
    let engine: CanvasEngine
    let onPickImage: () -> Void
    @AppStorage(DockPosition.toolbarKey) private var dock: DockPosition = .bottomCenter

    var body: some View {
        // The full bar when it fits, otherwise (Split View) a bar that scrolls sideways.
        ViewThatFits(in: .horizontal) {
            tools
            ScrollView(.horizontal, showsIndicators: false) { tools }
        }
        .background(Color.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.panelBorder, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.12), radius: 20, x: 0, y: 8)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("floatingToolbar")
    }

    private var tools: some View {
        HStack(spacing: 4) {
            ForEach(BoardTool.paletteTools) { tool in
                toolButton(tool)
                if tool == .eraser || tool == .diamond {
                    divider
                }
            }
            toolButton(.image, isActive: false, action: onPickImage)
            divider
            DockMenu(title: "Move toolbar", position: $dock, size: CGSize(width: 34, height: 42))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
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
                .frame(width: 42, height: 42)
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
            .frame(width: 1, height: 26)
            .padding(.horizontal, 4)
    }
}
