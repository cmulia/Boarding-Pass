import AppKit
import SwiftUI

@main
struct BoardingPassApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session = TestSession.shared

    var body: some Scene {
        Window("Boarding Pass", id: "main") {
            ContentView()
                .environmentObject(session)
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !TestSession.shared.isRunning
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard TestSession.shared.isRunning else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "A media test is running"
        a.informativeText = "Use “Stop test…” first, then quit. Quitting now would leave the drive half-tested."
        a.addButton(withTitle: "OK")
        a.runModal()
        return .terminateCancel
    }
}
