//  SpektraLabApp.swift — the app's entry point.
//
//  One scene, one view model, one engine. The engine is created here and
//  lives for the app's life: it holds the baked constants (9.4 MB), the
//  setup cache and the GPU, and creating a second one would cost all three
//  again.

import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == CloudUploader.sessionID else {
            completionHandler()
            return
        }
        BackgroundEventsGate.shared.take(completionHandler)
        CloudUploader.shared.activate()
    }
}

@main
struct SpektraLabApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ViewModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
#if DEBUG
        DecoderProbe.runIfRequested()
#endif
        // Before anything else can fail: import crashes here never reach a
        // `catch`, so this is the only way the app can report its own death.
        CrashLog.install()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        CloudAlbumService.shared.kick()
                        DeviceReport.shared.kickIfDue()
                    }
                }
        }
    }
}
