import SwiftUI
import SwiftData

@main
struct InfiniteCanvasApp: App {
    var body: some Scene {
        WindowGroup {
            FileExplorerView()
        }
        .modelContainer(for: FileItem.self)
    }
}
