import SwiftUI

@main
struct OfflineTranslatorApp: App {
    @StateObject private var viewModel = TranslationViewModel()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(viewModel)
                .preferredColorScheme(.dark)
        }
    }
}
