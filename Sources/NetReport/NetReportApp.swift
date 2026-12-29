//
// Net Report - a macOS application for running a local amateur radio net.
// Copyright (C) 2026  kidvelvet (W7SKW)
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.
//

import SwiftUI

/// Asks before quitting would lose something. Check-ins live in memory until
/// the net is closed, so quitting mid-net offers to close it first.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by the app at launch so the prompt can describe what's at stake.
    static weak var session: NetSession?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session = Self.session else { return .terminateNow }
        // A cell still being typed in hasn't been left, so hasn't been saved.
        if let problem = session.commitOperatorEdits(), !Self.quitAnyway(despite: problem) { return .terminateCancel }
        // Closing the net comes back here when it is done, so it is asked about
        // first; the editor last, since it stays open if quitting is called off
        // after its changes are saved. With nothing to lose, nothing is asked.
        return session.mayGiveUpNet(to: .quit) && session.mayGiveUpAdditions() && session.mayGiveUpOperatorDraft()
            ? .terminateNow : .terminateCancel
    }

    private static func quitAnyway(despite problem: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit without saving what you typed?"
        alert.informativeText = problem
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Without Saving").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

@main
struct NetReportApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var session = NetSession()
    @State private var fonts = FontSettings()

    var body: some Scene {
        // A single window, not a WindowGroup: every window would share the one
        // session, so a second window would mirror the first — editor sheet
        // and all — and two editors on one entry could each save it.
        Window("Net Report", id: WindowID.main) {
            ContentView()
                .environment(session)
                .environment(fonts)
                .frame(minWidth: 820, minHeight: 600)
                .onAppear { AppDelegate.session = session }
                // Red close button quits (with confirmation) rather than
                // leaving the app running windowless in the Dock.
                .background(WindowCloseInterceptor())
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Net") { session.startNewNet() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Reveal Reports Folder") { session.revealOutputFolder() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Add Check-ins…") { session.presentAddCheckIn() }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(!session.netStarted)
                Button("Close Net…") { session.presentCloseNet() }
                    .disabled(!session.netStarted || session.isBusy)

                WindowMenuItems()

                Divider()

                Button("QRZ Account…") { session.presentCredentialsPrompt() }
                Button("Sign Out of QRZ") { session.signOutAndForgetCredentials() }
                    .disabled(!session.isSignedIn && !session.credentialsAreSaved)

                Divider()

                Button("Choose Database…") { session.chooseDatabaseInteractive() }

                Menu("Report Destinations") {
                    Button("Choose Check-in List Folder…") {
                        session.chooseCheckinListDirectoryInteractive()
                    }
                    Button("Choose Net Reports Folder…") {
                        session.chooseNetReportsDirectoryInteractive()
                    }
                    Divider()
                    Button("Reveal Check-in List Folder") { session.revealCheckinListFolder() }
                    Button("Reveal Net Reports Folder") { session.revealNetReportsFolder() }
                    Divider()
                    Button("Use Default Folders") { session.resetReportDirectories() }
                }

                Button("Import Net Reports from CSV…") { session.importReportCSVInteractive() }
                    .disabled(session.needsDatabaseChoice)
                Button("Import Operators from CSV…") { session.importUserCSVInteractive() }
                    .disabled(session.needsDatabaseChoice)

                Divider()

                Button("Run Setup Again…") { session.restartFirstRunSetup() }
                    .disabled(session.needsDatabaseChoice)
            }

            // Database management lives under Edit.
            CommandGroup(after: .pasteboard) {
                Divider()
                // Nothing is open to edit until a database has been chosen.
                DatabaseMenuItems(session: session)
                    .disabled(session.needsDatabaseChoice)
            }

            CommandGroup(after: .toolbar) {
                Button("Reset Font Sizes") { fonts.resetAll() }
            }
        }

        Window("Announcements", id: WindowID.announcements) {
            AnnouncementsView()
                .environment(session)
                .environment(fonts)
        }

        Window("Databases", id: WindowID.databases) {
            DatabaseManagerView()
                .environment(session)
                .environment(fonts)
        }
    }
}

enum WindowID {
    static let main = "main"
    static let announcements = "announcements"
    static let databases = "databases"
}

/// File-menu entries that open the app's secondary windows.
private struct WindowMenuItems: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Announcements") { openWindow(id: WindowID.announcements) }
            .keyboardShortcut("a", modifiers: [.command, .shift])
    }
}

/// Edit-menu entries for editing, backing up, or erasing either database.
private struct DatabaseMenuItems: View {
    @Environment(\.openWindow) private var openWindow
    let session: NetSession

    var body: some View {
        Button("Edit Databases…") { openWindow(id: WindowID.databases) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        Button("Add Operators…") {
            openWindow(id: WindowID.databases)
            session.isAddingOperators = true
        }
        .keyboardShortcut("k", modifiers: [.command, .shift])

        Menu("Report Database") {
            Button("Edit…") { openWindow(id: WindowID.databases) }
            Button("Back Up…") { session.backupDatabase(.reports) }
            Button("Erase…", role: .destructive) { session.confirmAndErase(.reports) }
        }

        Menu("Operator Directory") {
            Button("Edit…") { openWindow(id: WindowID.databases) }
            Button("Back Up…") { session.backupDatabase(.operators) }
            Button("Erase…", role: .destructive) { session.confirmAndErase(.operators) }
        }
    }
}
