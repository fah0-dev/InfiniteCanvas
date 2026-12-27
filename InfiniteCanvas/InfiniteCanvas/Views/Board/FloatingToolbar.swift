import SwiftUI

struct FloatingToolbar: View {
    let engine: CanvasEngine
    let onPickImage: () -> Void
    @AppStorage(ToolbarEdge.key) private var edge: ToolbarEdge = .bottom
    @State private var showGraph = false

    var body: some View {
        ViewThatFits(in: edge.isColumn ? .vertical : .horizontal) {
            tools
            ScrollView(edge.isColumn ? .vertical : .horizontal, showsIndicators: false) { tools }
        }
        .fixedSize(horizontal: edge.isColumn, vertical: !edge.isColumn)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .floatingCard(cornerRadius: 22)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("floatingToolbar")
        .sheet(isPresented: $showGraph) {
            GraphSheet(engine: engine)
        }
    }

    private var tools: some View {
        let layout = edge.isColumn ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ForEach(BoardTool.paletteTools) { tool in
                toolButton(tool)
                if tool == .diamond {
                    graphButton
                }
                if tool == .laser || tool == .diamond {
                    divider
                }
            }
            toolButton(.image, isActive: false, action: onPickImage)
            insertMenu
            divider
            moveMenu
        }
        .padding(edge.isColumn ? 5 : 8)
    }

    private var buttonSize: CGFloat { edge.isColumn ? 34 : 42 }

    private var graphButton: some View {
        Button {
            showGraph = true
        } label: {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.textPrimary)
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Graph")
    }

    private var insertMenu: some View {
        let specialActive = engine.activeTool == .stickyNote || engine.activeTool == .studyTape || engine.activeTool == .frame
        return Menu {
            Section("Cards & Study") {
                Button {
                    engine.addStickyNote()
                } label: {
                    Label("Sticky Note (بطاقة ملاحظة)", systemImage: "note.text")
                }
                Button {
                    engine.setTool(.studyTape)
                } label: {
                    Label("Study Tape (شريط مذاكرة مخفي)", systemImage: "eye.slash")
                }
                Button {
                    engine.setTool(.frame)
                } label: {
                    Label("Section Frame (إطار قسم)", systemImage: "macwindow")
                }
            }

            Section("Finance & Data") {
                Button {
                    engine.addTable()
                } label: {
                    Label("Financial Table (جدول مالي)", systemImage: "tablecells")
                }
                Button {
                    engine.addKPICard()
                } label: {
                    Label("KPI Metric Card (مؤشر مالي)", systemImage: "number.square")
                }
                Button {
                    engine.addChart()
                } label: {
                    Label("Vector Chart (رسم بياني)", systemImage: "chart.bar.xaxis")
                }
            }
        } label: {
            Image(systemName: "plus.square.on.square")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(specialActive ? Color.accent : Color.textPrimary)
                .frame(width: buttonSize, height: buttonSize)
                .background(specialActive ? Color.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityLabel("Insert smart item")
    }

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
            .frame(width: edge.isColumn ? 22 : 1, height: edge.isColumn ? 1 : 24)
            .padding(edge.isColumn ? .vertical : .horizontal, edge.isColumn ? 2 : 3)
    }
}
