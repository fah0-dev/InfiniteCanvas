import SwiftUI
import SwiftData

@main
struct InfiniteCanvasApp: App {
    init() {
        BoardFontRegistry.registerBundledFonts()
        CrashDiagnostics.shared.startMonitoring()
    }

    var body: some Scene {
        WindowGroup {
            FileExplorerView()
        }
        .modelContainer(for: FileItem.self)
    }
}
