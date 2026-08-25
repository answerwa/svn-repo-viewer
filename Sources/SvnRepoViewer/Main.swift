import SwiftUI

@main
struct SvnRepoViewerApp: App {
    @StateObject private var viewModel = SvnRepoViewerViewModel()

    var body: some Scene {
        WindowGroup {
            MainWindowView()
                .environmentObject(viewModel)
        }
        .windowStyle(.automatic)
        .defaultSize(width: 920, height: 600)

        // Show Log 独立窗口
        Window("SVN Log", id: "logWindow") {
            LogWindowView()
                .environmentObject(viewModel)
        }
        .defaultSize(width: 720, height: 520)
        .windowResizability(.contentMinSize)
    }
}
