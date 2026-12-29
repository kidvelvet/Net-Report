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
import NetReportKit

struct ContentView: View {
    @Environment(NetSession.self) private var session
    @State private var selection: Set<UUID> = []

    var body: some View {
        Group {
            if session.needsDatabaseChoice { DatabaseChoiceView() } else { net }
        }
        .overlay(alignment: .bottom) {
            if session.isBusy {
                ProgressView().controlSize(.small).padding(8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 8)
            }
        }
        // While a sheet is up the window can't show an alert of its own — it
        // would wait, invisibly, until the sheet closed — so the sheet shows it.
        .sessionAlert(when: activeSheet == nil)
        .sheet(item: Binding(
            get: { activeSheet },
            set: { newValue in
                // Only one sheet shows at a time; dismissing means "skip this step".
                guard newValue == nil else { return }
                switch activeSheet {
                case .checkIns:       session.closeCheckIns()
                case .editCheckIn:    session.cancelEdit()
                case .closeNet:       session.cancelClosing()
                case .firstRunSetup:  session.completeFirstRunSetup()
                case .credentials:    session.dismissCredentialsPrompt()
                case .databaseSetup:  session.skipSetup()
                case nil:             break
                }
            }
        )) { sheet in
            Group {
                switch sheet {
                case .firstRunSetup:      SetupWizardView()
                case .credentials:        QRZSignInView()
                case .databaseSetup:      DatabaseSetupView()
                case .checkIns(let page): CheckInSheetView(page: page)
                case .editCheckIn(let batch): EditCheckInView(batch: batch)
                case .closeNet:           CloseNetView()
                }
            }
            .sessionAlert(when: true)
        }
    }

    /// Everything but the opening choice of database.
    private var net: some View {
        VStack(spacing: 0) {
            OperatorBar()
            Divider()

            if let dbError = session.databaseError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(dbError).font(.caption)
                    Spacer()
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.15))
            }

            if session.netStarted {
                HSplitView {
                    VStack(alignment: .leading, spacing: 10) {
                        CheckInEntry()
                        CheckInTable(selection: $selection)
                            // A new net's rows are all new; don't carry a
                            // selection of rows that no longer exist.
                            .onChange(of: session.netStarted) { _, _ in selection = [] }
                    }
                    .padding(12)
                    .frame(minWidth: 460)

                    // VSplitView so the report panel and the activity log can be
                    // sized against each other — during a net you want the log
                    // large, while filling in the report you want the opposite.
                    VSplitView {
                        // Scrolls, so the buttons for the finished PDFs can be
                        // reached however small this pane is.
                        ScrollView { ReportPanel().padding(12) }
                            .frame(minHeight: 150, idealHeight: 330)
                        ActivityLog()
                            .padding(12)
                            .frame(minHeight: 120)
                        DatabasePanel()
                            .padding(12)
                            .frame(minHeight: 90)
                    }
                    .frame(minWidth: 300)
                }
            } else {
                StartPage()
            }
        }
    }

    /// An open check-in window wins: swapping another sheet in would interrupt
    /// taking check-ins. Whatever else was asked for (a QRZ sign-in from the
    /// File menu, say) appears as soon as it closes.
    private var activeSheet: ActiveSheet? {
        // The opening page comes before any of these.
        guard !session.needsDatabaseChoice else { return nil }
        if let batch = session.edit { return .editCheckIn(batch) }
        if let page = session.checkInPage { return .checkIns(page) }
        if session.isClosingNet { return .closeNet }
        if session.needsFirstRunSetup { return .firstRunSetup }
        if session.needsCredentials { return .credentials }
        if session.needsDatabaseSetup { return .databaseSetup }
        return nil
    }

    private enum ActiveSheet: Identifiable {
        case firstRunSetup
        case credentials
        case databaseSetup
        case checkIns(NetSession.CheckInPage)
        case editCheckIn(CheckInBatch)
        case closeNet

        var id: String {
            switch self {
            case .firstRunSetup:          return "firstRunSetup"
            case .credentials:            return "credentials"
            case .databaseSetup:          return "databaseSetup"
            // The same for both pages, so turning the page isn't a new sheet.
            case .checkIns:               return "checkIns"
            case .editCheckIn:            return "editCheckIn"
            case .closeNet:               return "closeNet"
            }
        }
    }
}

/// Before a net is started. The directory can be worked on without one.
private struct StartPage: View {
    @Environment(NetSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label("Start a Net", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("Enter your call sign above and start the net to begin logging check-ins.")
            } actions: {
                VStack(spacing: 8) {
                    Text("Not running a net?").foregroundStyle(.secondary)
                    HStack {
                        Button("Add Operators…", systemImage: "person.badge.plus") {
                            openWindow(id: WindowID.databases)
                            session.isAddingOperators = true
                        }
                        Button("Operator Directory…", systemImage: "person.2") {
                            openWindow(id: WindowID.databases)
                        }
                    }
                    .fixedSize()
                }
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.fill").foregroundStyle(.secondary)
                Text((session.outputDirectory.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text("· \(session.operatorCount) operator\(session.operatorCount == 1 ? "" : "s")")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Choose Another…") { session.chooseDatabaseInteractive() }
            }
            .font(.callout)
            .padding(10)
        }
    }
}

private extension View {
    /// The session's "Notice" alert, attached where it can actually be seen.
    func sessionAlert(when enabled: Bool) -> some View {
        modifier(SessionAlert(enabled: enabled))
    }
}

private struct SessionAlert: ViewModifier {
    @Environment(NetSession.self) private var session
    let enabled: Bool

    func body(content: Content) -> some View {
        content.alert("Notice",
                      isPresented: Binding(
                          get: { enabled && session.errorMessage != nil },
                          set: { if !$0 { session.errorMessage = nil } }
                      )) {
            Button("OK", role: .cancel) { session.errorMessage = nil }
        } message: {
            Text(session.errorMessage ?? "")
        }
    }
}

// MARK: - QRZ sign-in

private struct QRZSignInView: View {
    @Environment(NetSession.self) private var session
    @State private var username = ""
    @State private var password = ""
    @State private var saveToKeychain = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign in to QRZ.com").font(.title2.bold())
                Text("Net Report looks up call signs with your own QRZ account. "
                     + "A QRZ XML subscription is required for full address data.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("User name")
                    TextField("Your QRZ call sign or user name", text: $username)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Password")
                    SecureField("QRZ password", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submit() }
                }
            }

            Toggle("Save to my Keychain", isOn: $saveToKeychain)
            Text("Saved logins are kept in the macOS Keychain — never in a file or "
                 + "in the report database.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if session.isSignedIn {
                    Button("Cancel") { session.dismissCredentialsPrompt() }
                }
                Spacer()
                Button("Not Now") { session.dismissCredentialsPrompt() }
                Button("Sign In") { submit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return)
                    .disabled(session.isBusy
                              || username.trimmingCharacters(in: .whitespaces).isEmpty
                              || password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { username = session.qrzUsername ?? "" }
    }

    private func submit() {
        Task { await session.signIn(username: username,
                                    password: password,
                                    saveToKeychain: saveToKeychain) }
    }
}

// MARK: - First-run database setup

private struct DatabaseSetupView: View {
    @Environment(NetSession.self) private var session
    @State private var startingText = "1"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set Up the Net Report Database").font(.title2.bold())
                Text("The database is empty. Import your existing message log, or choose the "
                     + "starting message number for your first net report.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            GroupBox {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Import existing CSV").font(.headline)
                        Text("Load a message_index.csv in the original format.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Import CSV…") { session.importReportCSVInteractive() }
                }
                .padding(6)
            }

            GroupBox {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Start fresh").font(.headline)
                        Text("Set the message number your first net report will use.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("1", text: $startingText)
                        .frame(width: 70)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                    Button("Use Number") {
                        if let number = Int(startingText.trimmingCharacters(in: .whitespaces)), number >= 0 {
                            session.applyStartingNumber(number)
                        } else {
                            session.errorMessage = "Enter a whole number of 0 or more."
                        }
                    }
                }
                .padding(6)
            }

            HStack {
                Spacer()
                Button("Skip (start at 1)") { session.skipSetup() }
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - Database panel

private struct DatabasePanel: View {
    @Environment(NetSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        GroupBox("Databases") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Data folder").font(.caption).foregroundStyle(.secondary)
                Text(session.outputDirectory.path)
                    .font(.caption.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Button("Change Folder…") { session.chooseDatabaseInteractive() }
                    Spacer()
                    // Edit / back up / erase either database in one place.
                    Button("Manage…") { openWindow(id: WindowID.databases) }
                }
            }
            .padding(4)
        }
    }
}

// MARK: - Per-box font control

/// Compact stepper that adjusts (and persists) the font size of one box.
struct FontSizeControl: View {
    @Environment(FontSettings.self) private var fonts
    let box: FontSettings.Box

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "textformat.size")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Stepper(
                value: Binding(get: { fonts.size(box) }, set: { fonts.setSize(box, $0) }),
                in: FontSettings.range,
                step: 1
            ) {
                Text("\(Int(fonts.size(box)))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 16)
            }
            .labelsHidden()
        }
        .controlSize(.mini)
        .help("Font size for the \(box.title)")
    }
}

// MARK: - Operator bar

private struct OperatorBar: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts

    var body: some View {
        @Bindable var session = session
        let size = fonts.cgSize(.operatorBar)

        HStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Net Control").font(.system(size: size + 3, weight: .bold))
                Text("Oregon D1 Net").font(.system(size: max(size - 2, 8)))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // QRZ account status / sign-in.
            Button {
                session.presentCredentialsPrompt()
            } label: {
                if let user = session.qrzUsername {
                    Label("QRZ: \(user)", systemImage: "person.badge.key.fill")
                } else {
                    Label("Sign in to QRZ", systemImage: "exclamationmark.lock.fill")
                }
            }
            .font(.system(size: max(size - 1, 8)))
            .help(session.isSignedIn
                  ? "Signed in to QRZ.com — click to change accounts"
                  : "Sign in to QRZ.com to look up call signs")

            Divider().frame(height: 18)

            if session.netStarted {
                Label(session.operatorCallSign, systemImage: "person.fill")
                    .font(.system(size: size, design: .monospaced))
                Text("·").foregroundStyle(.secondary)
                Text("\(session.totalCheckins) check-ins")
                    .font(.system(size: size))
                    .foregroundStyle(.secondary)
                Button("New Net") { session.startNewNet() }
            } else {
                TextField("Your call sign", text: $session.operatorCallSign)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: size, design: .monospaced))
                    .frame(width: 160)
                    .onSubmit { Task { await session.startNet() } }
                Button("Start Net") { Task { await session.startNet() } }
                    .keyboardShortcut(.return)
                    .disabled(session.isBusy)
            }

            Divider().frame(height: 18)
            FontSizeControl(box: .operatorBar)
        }
        .padding(12)
    }
}

// MARK: - Check-in entry

private struct CheckInEntry: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts

    var body: some View {
        @Bindable var session = session
        let size = fonts.cgSize(.checkInEntry)

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Add Check-ins").font(.system(size: size + 1, weight: .semibold))
                Spacer()
                FontSizeControl(box: .checkInEntry)
            }
            HStack {
                Button {
                    session.presentAddCheckIn()
                } label: {
                    let waiting = session.batch.waitingCount
                    Label(waiting > 0 ? "Add Check-ins… (\(waiting) waiting)" : "Add Check-ins…",
                          systemImage: "plus.circle.fill")
                        .font(.system(size: size))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("k", modifiers: .command)

                Button("Break") { session.takeBreak() }
                    .font(.system(size: size))
                    .help("Review and submit anyone waiting, then log the break")
                Spacer()
                AnnouncementsButton(size: size)
            }
            Text("Opens a spreadsheet: type each call sign and the rest fills in. "
                 + "Break shows everyone taken down, to recognize and then submit.")
                .font(.system(size: max(size - 2, 8)))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Opens the Announcements window, badged with the current count.
private struct AnnouncementsButton: View {
    @Environment(NetSession.self) private var session
    @Environment(\.openWindow) private var openWindow
    let size: CGFloat

    var body: some View {
        // Badge counts announcements still to read, so it clears as they're done.
        let pending = session.pendingAnnouncementCount
        Button {
            openWindow(id: WindowID.announcements)
        } label: {
            Label(pending > 0 ? "Announcements (\(pending))" : "Announcements",
                  systemImage: "megaphone.fill")
                .font(.system(size: size))
        }
        .tint(pending > 0 ? .orange : nil)
        .help("Show every station flagged with an announcement or QST")
    }
}

// MARK: - Check-in table

private struct CheckInTable: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts
    @Binding var selection: Set<UUID>
    @State private var pendingDeletion: Set<UUID>?

    /// "Delete K7ABC?" for one row, or a count for several.
    private var deletionPrompt: String {
        guard let ids = pendingDeletion else { return "" }
        if ids.count == 1, let id = ids.first,
           let checkIn = session.checkIns.first(where: { $0.id == id }) {
            return "Delete \(checkIn.callSign)?"
        }
        return "Delete \(ids.count) check-ins?"
    }

    var body: some View {
        let size = fonts.cgSize(.checkInTable)

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Check-ins").font(.system(size: size + 1, weight: .semibold))
                Spacer()
                FontSizeControl(box: .checkInTable)
                Button(role: .destructive) {
                    pendingDeletion = selection
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(selection.isEmpty)
            }

            Table(session.checkIns, selection: $selection) {
                TableColumn("") { checkIn in
                    if checkIn.hasAnnouncement {
                        Image(systemName: checkIn.announcementCompleted
                              ? "checkmark.circle.fill" : "megaphone.fill")
                            .foregroundStyle(checkIn.announcementCompleted ? .green : .orange)
                            .help(checkIn.announcementCompleted
                                  ? "Announcement read" : "Has an announcement")
                    }
                }
                .width(18)
                TableColumn("Call Sign") {
                    Text($0.callSign).font(.system(size: size, design: .monospaced))
                }
                .width(min: 80, ideal: 90)
                TableColumn("Name", value: \.name)
                TableColumn("Nickname", value: \.nickname)
                TableColumn("City", value: \.city)
                TableColumn("County", value: \.county)
                TableColumn("State", value: \.state).width(min: 44, ideal: 50)
                TableColumn("Notes", value: \.notes)
            }
            .font(.system(size: size))
            .frame(minHeight: 280)
            // Right-click a row to edit or delete it.
            .contextMenu(forSelectionType: CheckIn.ID.self) { ids in
                if ids.count == 1, let id = ids.first {
                    Button("Edit…") { session.presentEditCheckIn(id: id) }
                    Divider()
                    Button("Delete…", role: .destructive) { pendingDeletion = ids }
                } else if ids.count > 1 {
                    Button("Delete \(ids.count) Check-ins…", role: .destructive) {
                        pendingDeletion = ids
                    }
                } else {
                    Button("Add Check-ins…") { session.presentAddCheckIn() }
                }
            } primaryAction: { ids in
                // Double-click opens the editor.
                if let id = ids.first, ids.count == 1 { session.presentEditCheckIn(id: id) }
            }
            .confirmationDialog(
                deletionPrompt,
                isPresented: Binding(get: { pendingDeletion != nil },
                                     set: { if !$0 { pendingDeletion = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let ids = pendingDeletion {
                        session.deleteCheckIns(ids: ids)
                        selection.subtract(ids)
                    }
                    pendingDeletion = nil
                }
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
            }
        }
    }
}

// MARK: - Traffic and closing the net

/// Counts traffic as it is passed, on the main screen.
private struct TrafficCounter: View {
    @Environment(NetSession.self) private var session

    var body: some View {
        @Bindable var session = session
        HStack {
            Text("Additional traffic")
            Spacer()
            Stepper(value: $session.additionalTraffic, in: NetSession.trafficRange) {
                Text("\(session.additionalTraffic)").monospacedDigit()
            }
            .frame(width: 120)
            .accessibilityLabel("Additional traffic")
        }
        .help("Pieces of traffic passed during the net, besides the net report itself")
    }
}

/// Asked before the reports are created, starting from the running count.
private struct CloseNetView: View {
    @Environment(NetSession.self) private var session
    /// Kept as text: a number field only takes on what was typed once it is
    /// left, so clicking Create Reports straight away would use the old value.
    @State private var answer = ""
    @State private var numbering = NetSession.MessageNumbering.keep
    @FocusState private var isFocused: Bool

    /// Nil when the answer isn't a number that makes sense. Blank means none.
    private var additional: Int? {
        let text = answer.trimmingCharacters(in: .whitespaces)
        guard let number = text.isEmpty ? 0 : Int(text), NetSession.trafficRange.contains(number) else { return nil }
        return number
    }

    var body: some View {
        let count = session.totalCheckins

        VStack(alignment: .leading, spacing: 14) {
            Text("Close the Net").font(.title2.bold())
            Text("\(count) check-in\(count == 1 ? "" : "s"), reported to \(session.receivingStation).")
                .foregroundStyle(.secondary)

            HStack {
                Text("How many additional pieces of traffic were passed?")
                Spacer()
                TextField("0", text: $answer)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 50)
                    .focused($isFocused)
                Stepper("", value: Binding(get: { additional ?? 0 }, set: { answer = String($0) }),
                        in: NetSession.trafficRange)
                    .labelsHidden()
            }
            sum("The net report itself", "1").foregroundStyle(.secondary)
            Divider()
            sum("Traffic on the NTS form", additional.map { String(1 + $0) } ?? "—").fontWeight(.semibold)

            if let earlier = session.replaceableReport {
                Divider()
                Text("This net was already reported as message #\(earlier.messageNumber).")
                Picker("Message number", selection: $numbering) {
                    Text("Keep #\(earlier.messageNumber) and update the report").tag(NetSession.MessageNumbering.keep)
                    Text("Make a new message, #\(session.nextMessageNumber)").tag(NetSession.MessageNumbering.new)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(numbering == .keep ? "The original PDFs are kept as backups." : "Both reports are kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Cancel") { session.cancelClosing() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(createTitle) {
                    if let additional { Task { await session.closeNet(additionalTraffic: additional, numbering: numbering) } }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(additional == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            answer = String(session.additionalTraffic)
            isFocused = true
        }
    }

    private var createTitle: String {
        switch session.afterClosing {
        case .quit:   "Create Reports and Quit"
        case .newNet: "Create Reports and Start New Net"
        case nil:     "Create Reports"
        }
    }

    /// A figure lined up beneath the one being typed.
    private func sum(_ label: String, _ figure: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(figure).monospacedDigit().padding(.trailing, 36)
        }
    }
}

// MARK: - Report panel

private struct ReportPanel: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts

    var body: some View {
        @Bindable var session = session
        let size = fonts.cgSize(.reportPanel)

        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Receiving station")
                    Spacer()
                    TextField("CALL", text: $session.receivingStation)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: size, design: .monospaced))
                        .frame(width: 120)
                }
                HStack {
                    Text("Nickname")
                    Spacer()
                    TextField("optional", text: $session.receivingNickname)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                }
                Text("Replaces their first name on the radiogram — e.g. “Theodore Marks” "
                     + "becomes “Ted Marks”.")
                    .font(.system(size: max(size - 2, 8)))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TrafficCounter()
                Text("The form will show \(session.trafficTotal): these, plus the net report itself.")
                    .font(.system(size: max(size - 2, 8)))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    session.presentCloseNet()
                } label: {
                    Label("Close Net…", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.isBusy)
                .help("Create the check-in list and the net report on the NTS form")

                if let result = session.lastResult {
                    Divider()
                    HStack {
                        Button("Open Check-in List") { session.openCheckinList() }
                        Button("Open Net Report") { session.openNetReport() }
                        Button("Reveal Folder") { session.revealOutputFolder() }
                    }
                    Text(result.nts.summaryText)
                        .font(.system(size: max(size - 1, 8), design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: size))
            .padding(4)
        } label: {
            HStack {
                Text("NTS Report").font(.system(size: size + 1, weight: .semibold))
                Spacer()
                FontSizeControl(box: .reportPanel)
            }
        }
    }
}

// MARK: - Activity log

private struct ActivityLog: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts

    var body: some View {
        let size = fonts.cgSize(.activityLog)

        GroupBox {
            ScrollViewReader { proxy in
                ScrollView {
                    // Lazy, because the log is the one thing that grows all
                    // night: an eager VStack lays out every past entry again on
                    // each append, so the cost over a whole net is quadratic.
                    // Indices rather than Array(enumerated()) for the same
                    // reason — that rebuilt a paired array every redraw.
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(session.log.indices, id: \.self) { index in
                            // Entries can span lines (a check-in carries its
                            // notes underneath), so let them wrap fully — this
                            // is what net control reads from during the net.
                            Text(session.log[index])
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .font(.system(size: size, design: .monospaced))
                    .padding(4)
                }
                .onChange(of: session.log.count) { _, count in
                    if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
            .frame(minHeight: 120)
        } label: {
            HStack {
                Text("Activity").font(.system(size: size + 2, weight: .semibold))
                Spacer()
                FontSizeControl(box: .activityLog)
            }
        }
    }
}
