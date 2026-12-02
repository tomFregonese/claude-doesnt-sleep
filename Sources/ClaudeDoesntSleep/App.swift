import AppKit
import SwiftUI

@main
struct ClaudeDoesntSleepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var controller = Controller.shared
    @ObservedObject private var updater = Updater.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(controller)
        } label: {
            Image(nsImage: Icons.menuBar(controller.decision.status.icon, scale: controller.iconScale,
                                         updateBadge: updater.updateAvailable))
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if LaunchAgent.handOffIfNeeded(runAtLoad: Controller.shared.store.launchAtLogin) {
            exit(0)   // launchd now runs (and supervises) the app
        }
    }

    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Controller.shared.start()
        Updater.shared.start()
        // launchd stops the app with SIGTERM (logout, bootout, app moved): quit cleanly, like Quit,
        // so SleepDisabled is released and it does not count as a crash.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        sigterm = source
    }

    func applicationWillTerminate(_ notification: Notification) {
        Controller.shared.shutdown()
    }
}
