import SwiftUI

struct BoardTopBar: View {
    let title: String
    let engine: CanvasEngine
    @Binding var fingerDrawing: Bool
    @Binding var partialEraser: Bool
    @Binding var holdToSnapShapes: Bool
    let onBack: () -> Void
    let onExportPNG: () -> Void
    let onExportPDF: () -> Void
    let onExportFramesPDF: () -> Void
    let onExportArchive: () -> Void
    let onSelectAll: () -> Void
    let onZoomToFit: () -> Void
    let onTranslate: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .frame(width: 38, height: 38)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to files")

                Text(title)
                    .font(Theme.uiFont(17, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 240, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .floatingCard(cornerRadius: 18)

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                barButton("arrow.uturn.backward", label: "Undo", action: { engine.undo() })
                    .disabled(!engine.canUndo)
                    .opacity(engine.canUndo ? 1 : 0.35)
                    .keyboardShortcut("z", modifiers: .command)

                barButton("arrow.uturn.forward", label: "Redo", action: { engine.redo() })
                    .disabled(!engine.canRedo)
                    .opacity(engine.canRedo ? 1 : 0.35)
                    .keyboardShortcut("z", modifiers: [.command, .shift])

                barDivider

                if engine.hasStudyTapes {
                    let allRevealed = engine.allStudyTapesRevealed
                    barButton(
                        allRevealed ? "eye" : "eye.slash",
                        label: allRevealed ? "Cover study answers" : "Reveal study answers",
                        isActive: allRevealed
                    ) {
                        engine.setAllStudyTapesRevealed(!allRevealed)
                    }
                }

                if !engine.frames.isEmpty {
                    framesMenu
                }

                paperMenu

                barButton("character.bubble", label: "Translate", action: onTranslate)

                Menu {
                    Button { onExportPNG() } label: { Label("PNG Image", systemImage: "photo") }
                    Button { onExportPDF() } label: { Label("PDF Document", systemImage: "doc.richtext") }
                    if !engine.frames.isEmpty {
                        Button {
                            onExportFramesPDF()
                        } label: {
                            Label("PDF Slides (Frames)", systemImage: "rectangle.stack")
                        }
                    }
                    Divider()
                    Button {
                        onExportArchive()
                    } label: {
                        Label("Editable Board (.icboard)", systemImage: "shippingbox")
                    }
                } label: {
                    barIcon("square.and.arrow.up")
                }
                .accessibilityLabel("Export board")

                Menu {
                    Button { onSelectAll() } label: { Label("Select All", systemImage: "square.dashed") }
                        .keyboardShortcut("a", modifiers: .command)
                    Button {
                        engine.duplicateSelection()
                    } label: {
                        Label("Duplicate Selection", systemImage: "plus.square.on.square")
                    }
                    .disabled(engine.selection.isEmpty)
                    .keyboardShortcut("d", modifiers: .command)

                    Button {
                        engine.copySelection()
                    } label: {
                        Label("Copy Selection", systemImage: "doc.on.doc")
                    }
                    .disabled(engine.selection.isEmpty)
                    .keyboardShortcut("c", modifiers: .command)

                    Button {
                        engine.paste()
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .disabled(!engine.canPaste)
                    .keyboardShortcut("v", modifiers: .command)

                    if !engine.selection.isEmpty {
                        Button(role: .destructive) {
                            engine.deleteSelection()
                        } label: {
                            Label("Delete Selection", systemImage: "trash")
                        }
                        .keyboardShortcut(.delete, modifiers: [])
                    }

                    Divider()
                    Button { onZoomToFit() } label: { Label("Zoom to Fit", systemImage: "arrow.up.left.and.arrow.down.right") }
                    Toggle(isOn: $partialEraser) { Label("Partial Eraser (Split Ink)", systemImage: "scissors") }
                    Toggle(isOn: $holdToSnapShapes) { Label("Hold to Snap Shapes", systemImage: "wand.and.rays") }
                    Toggle(isOn: $fingerDrawing) { Label("Draw with Finger", systemImage: "hand.draw") }
                } label: {
                    barIcon("ellipsis")
                }
                .accessibilityLabel("More board actions")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .floatingCard(cornerRadius: 18)
        }
    }

    private var paperMenu: some View {
        Menu {
            ForEach(PaperStyle.allCases) { style in
                Button {
                    engine.setPaperStyle(style)
                } label: {
                    HStack {
                        Label(style.title, systemImage: style.symbolName)
                        if engine.paperStyle == style {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            barIcon("grid", isActive: engine.paperStyle != .blank)
        }
        .accessibilityLabel(engine.gridEnabled ? "Hide grid" : "Show grid")
    }

    private var framesMenu: some View {
        let allFrames = engine.frames
        return Menu {
            Button {
                engine.startPresentation()
            } label: {
                Label("Present Frames (وضع العرض)", systemImage: "play.rectangle.fill")
            }
            Divider()
            ForEach(Array(allFrames.enumerated()), id: \.element.id) { index, section in
                Button {
                    engine.focusOnFrame(section)
                } label: {
                    Label("\(index + 1). \(section.text.isEmpty ? "Section" : section.text)", systemImage: "macwindow")
                }
            }
        } label: {
            barIcon("play.rectangle", isActive: engine.isPresenting)
        }
        .accessibilityLabel("Frames and presentation")
    }

    private func barButton(_ symbol: String, label: String, isActive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            barIcon(symbol, isActive: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func barIcon(_ symbol: String, isActive: Bool = false) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(isActive ? Color.accent : Color.textPrimary)
            .frame(width: 36, height: 36)
            .background(isActive ? Color.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.panelBorder)
            .frame(width: 1, height: 22)
            .padding(.horizontal, 3)
    }
}
