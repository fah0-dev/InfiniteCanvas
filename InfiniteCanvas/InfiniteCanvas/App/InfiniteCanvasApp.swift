import SwiftUI
import SwiftData

@main
struct InfiniteCanvasApp: App {
    init() {
        CrashDiagnostics.shared.startMonitoring()
    }

    var body: some Scene {
        WindowGroup {
            FileExplorerView()
        }
        .modelContainer(for: FileItem.self)
    }
}
