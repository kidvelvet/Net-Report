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

import Foundation
import Observation
import AppKit
import UniformTypeIdentifiers
import NetReportKit

/// Drives the net-control workflow: operator setup, QRZ check-ins, report
/// generation, and the report database. GUI equivalent of `main()` in the
/// original `ham_lookup.py`, with the CSV message index replaced by a SQLite
/// database that can live locally or in a shared/synced data folder.
@MainActor
@Observable
final class NetSession {

    // MARK: Operator
    var operatorCallSign = ""
    private(set) var operatorRecord: HamRecord?
    private(set) var netStarted = false
    /// Changes with every new net. Anything that waits on QRZ compares it
    /// afterwards, so a report or check-in begun for one net can't land in the next.
    private var netID = UUID()

    // MARK: Check-ins
    private(set) var checkIns: [CheckIn] = []

    // MARK: Report inputs
    var receivingStation = ""
    /// Optional nickname for the receiving operator: replaces their given name on
    /// the radiogram ("Theodore Marks" + "Ted" → "Ted Marks").
    var receivingNickname = ""
    /// Pieces of traffic passed during the net, counted as they happen. The net
    /// report is itself one, so it isn't included here.
    var additionalTraffic = 0
    static let trafficRange = 0...99
    /// What the NTS form shows: the net report plus anything else passed.
    var trafficTotal: Int { 1 + max(0, additionalTraffic) }

    // MARK: Output / status
    private(set) var outputDirectory: URL
    private(set) var log: [String] = []
    private(set) var isBusy = false
    var errorMessage: String?
    private(set) var lastResult: NetReportResult?

    // MARK: Taking check-ins
    /// Call signs taken down but not yet submitted. Kept when the window is
    /// closed, so nothing typed is lost by closing it.
    @ObservationIgnored private(set) lazy var batch = makeBatch()
    /// Which page of the check-in window is showing; nil when it is closed.
    private(set) var checkInPage: CheckInPage?
    /// One logged check-in opened for changing.
    private(set) var edit: CheckInBatch?
    /// True while Submit waits for lookups, when a second click would log
    /// everything twice.
    private(set) var isSubmitting = false

    enum CheckInPage { case entry, summary }

    // MARK: Closing the net
    /// True while the question about additional traffic is up.
    private(set) var isClosingNet = false
    /// What the net is being closed in order to do. It follows once the reports
    /// are saved.
    private(set) var afterClosing: NextStep?
    enum NextStep { case quit, newNet }
    /// Replaced in tests, which mustn't quit.
    @ObservationIgnored var quit: @MainActor () -> Void = { NSApplication.shared.terminate(nil) }

    /// What to do about the message number when a net is reported again.
    enum MessageNumbering { case keep, new }

    /// This net's earlier report, when there is one that can still be updated.
    /// Its row may be gone, or the data folder changed, since it was made.
    var replaceableReport: NetReportResult? {
        lastResult.flatMap { isLogged($0) ? $0 : nil }
    }

    private func isLogged(_ report: NetReportResult) -> Bool {
        database.reportID(messageNumber: report.messageNumber, pdfPath: report.netReportURL.path) != nil
    }

    // MARK: Database
    private(set) var database: NetDatabase
    /// Local operator directory — a *separate* database from the report log.
    private(set) var userDatabase: UserDatabase
    /// Non-nil when the database could not be opened at the chosen location and a
    /// temporary in-memory database is in use.
    private(set) var databaseError: String?
    /// True when the database is empty and first-run setup hasn't been completed.
    private(set) var needsDatabaseSetup = false
    /// True from launch until a database has been chosen. Nothing is open before
    /// then: what is in `database` and `userDatabase` is an empty stand-in.
    private(set) var needsDatabaseChoice = false
    /// Data folders used before, newest first, the current one included.
    private(set) var recentFolders: [URL] = []

    // MARK: QRZ account
    /// Signed-in QRZ user name, for display. Nil when not signed in.
    private(set) var qrzUsername: String?
    /// True while the QRZ sign-in sheet should be shown.
    var needsCredentials = false
    private(set) var credentialsAreSaved = false

    // MARK: First-run setup
    /// True until the setup wizard has been completed on *this* machine. Stored
    /// per-machine (not in the database) so a new computer pointed at a shared
    /// data folder still gets asked where that folder is.
    private(set) var needsFirstRunSetup = false

    private static let dataFolderKey = "dataFolder"
    private static let recentFoldersKey = "recentDataFolders"
    private static let setupCompleteKey = "hasCompletedFirstRunSetup"
    private static let checkinListFolderKey = "checkinListFolder"
    private static let netReportsFolderKey = "netReportsFolder"
    private var client: QRZClient?
    private let defaults: UserDefaults
    private let urlSession: URLSession

    // MARK: Report destinations

    /// Where each kind of PDF is filed. Nil means "the usual subfolder of the
    /// data folder", so the default keeps following the data folder around;
    /// setting one pins that kind of report to a folder of its own.
    private(set) var checkinListDirectoryOverride: URL?
    private(set) var netReportsDirectoryOverride: URL?

    /// The folder check-in lists are actually written to.
    var checkinListDirectory: URL {
        checkinListDirectoryOverride
            ?? outputDirectory.appendingPathComponent(NetReportBuilder.checkinListFolder,
                                                      isDirectory: true)
    }

    /// The folder net reports are actually written to.
    var netReportsDirectory: URL {
        netReportsDirectoryOverride
            ?? outputDirectory.appendingPathComponent(NetReportBuilder.netReportsFolder,
                                                      isDirectory: true)
    }

    /// Pick a folder for one kind of report. Passing nil restores the default.
    func setCheckinListDirectory(_ url: URL?) {
        checkinListDirectoryOverride = url
        defaults.set(url, forKey: Self.checkinListFolderKey)
        append(log: url == nil
               ? "Check-in lists will use the default folder again."
               : "Check-in lists will be saved to \(checkinListDirectory.path).")
    }

    func setNetReportsDirectory(_ url: URL?) {
        netReportsDirectoryOverride = url
        defaults.set(url, forKey: Self.netReportsFolderKey)
        append(log: url == nil
               ? "Net reports will use the default folder again."
               : "Net reports will be saved to \(netReportsDirectory.path).")
    }

    func chooseCheckinListDirectoryInteractive() {
        if let url = chooseFolder(titled: "Choose where check-in list PDFs are saved.",
                                  startingAt: checkinListDirectory) {
            setCheckinListDirectory(url)
        }
    }

    func chooseNetReportsDirectoryInteractive() {
        if let url = chooseFolder(titled: "Choose where net report PDFs are saved.",
                                  startingAt: netReportsDirectory) {
            setNetReportsDirectory(url)
        }
    }

    /// Put both kinds of report back under the data folder.
    func resetReportDirectories() {
        setCheckinListDirectory(nil)
        setNetReportsDirectory(nil)
    }

    private func chooseFolder(titled message: String, startingAt: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = startingAt
        panel.message = message
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func revealCheckinListFolder() { reveal(checkinListDirectory) }
    func revealNetReportsFolder() { reveal(netReportsDirectory) }

    private func reveal(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The defaults are what the app runs with. Tests pass their own settings
    /// store and network session, and skip restoring a login, so they never
    /// touch this Mac's preferences, Keychain, or data folder.
    init(defaults: UserDefaults = .standard,
         urlSession: URLSession = QRZClient.ephemeralSession,
         restoringLogin: Bool = true) {
        self.defaults = defaults
        self.urlSession = urlSession
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let defaultFolder = docs.appendingPathComponent("Net Report", isDirectory: true)
        let folder = defaults.url(forKey: Self.dataFolderKey) ?? defaultFolder
        outputDirectory = folder

        // Start on in-memory DBs, then open the real ones. `try!` rather than
        // `(try?)!` so that if this ever did fail the crash report names the
        // SQLite error instead of an opaque "unexpectedly found nil". Opening
        // an in-memory database touches no filesystem, so there is no
        // attacker-influenced input that can make it fail.
        database = try! NetDatabase(path: ":memory:")
        userDatabase = try! UserDatabase(path: ":memory:")
        checkinListDirectoryOverride = defaults.url(forKey: Self.checkinListFolderKey)
        netReportsDirectoryOverride = defaults.url(forKey: Self.netReportsFolderKey)

        recentFolders = ((defaults.object(forKey: Self.recentFoldersKey) as? [String]) ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }

        if restoringLogin { restoreCredentials() }

        needsFirstRunSetup = !defaults.bool(forKey: Self.setupCompleteKey)
        needsDatabaseChoice = !needsFirstRunSetup
        if needsFirstRunSetup {
            openDatabase(at: folder)
            // The wizard covers sign-in and database setup; suppress the
            // one-off sheets that would otherwise compete with it.
            needsCredentials = false
            needsDatabaseSetup = false
        }
    }

    // MARK: - First-run setup wizard

    /// Row counts and the next message number, shown on the wizard and in the
    /// database manager.
    ///
    /// Cached rather than queried on demand: SwiftUI reads these many times per
    /// render, and as stored properties `@Observable` can also track them, so
    /// the views actually refresh after an import or erase.
    private(set) var operatorCount = 0
    private(set) var reportCount = 0
    private(set) var nextMessageNumber = 1
    var foundExistingData: Bool { operatorCount > 0 || reportCount > 0 }

    /// Bumped on every write to either database, so the database manager
    /// window — open beside a running net — reloads instead of going stale.
    private(set) var databaseRevision = 0

    /// Re-read the cached operator count. Use after directory-only changes so we
    /// don't scan the report log for nothing.
    private func refreshOperatorCount() {
        operatorCount = userDatabase.count()
        databaseRevision &+= 1
    }

    /// Every write to the operator directory goes through these two helpers, so
    /// the cached `operatorCount` can never be left stale by a new call site.
    ///
    /// Filed under the call sign asked about: QRZ answers for a former one with
    /// the operator's present one.
    private func storeDirectoryInfo(_ record: HamRecord, as call: String) {
        var record = record
        record.callSign = call
        try? userDatabase.saveDirectoryInfo(record)
        refreshOperatorCount()   // also bumps databaseRevision
    }

    /// `isNew: false` skips the recount: `save` upserts on the call sign, so if
    /// the caller already established the row exists, the write is an UPDATE and
    /// the count cannot have changed. That spares a COUNT(*) per check-in.
    private func storeOperator(_ entry: UserEntry, isNew: Bool = true) throws {
        try userDatabase.save(entry)
        if isNew { refreshOperatorCount() } else { databaseRevision &+= 1 }
    }

    /// Re-read the cached report figures after report-log changes.
    private func refreshReportCounts() {
        reportCount = database.reportCount()
        nextMessageNumber = database.nextMessageNumber()
        databaseRevision &+= 1
    }

    /// Re-read every cached count. Use when both databases may have changed
    /// (opening a data folder, finishing setup).
    private func refreshCounts() {
        refreshOperatorCount()
        refreshReportCounts()
    }

    /// Finish the wizard and go to the main window.
    func completeFirstRunSetup() {
        defaults.set(true, forKey: Self.setupCompleteKey)
        try? database.markSetupDone()
        needsFirstRunSetup = false
        refreshSetupState()
        append(log: "Setup complete. Data folder: \(outputDirectory.path)")
    }

    /// Re-run the wizard on demand (File ▸ Run Setup Again…).
    func restartFirstRunSetup() {
        needsFirstRunSetup = true
    }

    /// Import operators from a CSV chosen by the user. Returns the count.
    @discardableResult
    func importUserCSV(from url: URL) -> Int? {
        do {
            let count = try userDatabase.importCSV(from: url)
            append(log: "Imported \(count) operator\(count == 1 ? "" : "s") from \(url.lastPathComponent).")
            refreshOperatorCount()
            return count
        } catch {
            errorMessage = "Operator import failed: \(error.localizedDescription)"
            return nil
        }
    }

    /// Panel + import for the operator directory CSV.
    @discardableResult
    func importUserCSVInteractive() -> Int? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsOtherFileTypes = true
        panel.message = "Choose a CSV of operators to import. "
            + "It needs a header row including a call sign column."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return importUserCSV(from: url)
    }

    /// Panel + restore for a backed-up operator directory (`.sqlite`).
    /// Returns the number of operators after restoring, or nil if cancelled.
    @discardableResult
    func importUserBackupInteractive() -> Int? {
        guard let url = chooseBackupFile(kind: .operators) else { return nil }
        do {
            try userDatabase.restore(from: url)
            refreshOperatorCount()
            append(log: "Restored \(operatorCount) operator"
                   + "\(operatorCount == 1 ? "" : "s") from \(url.lastPathComponent).")
            return operatorCount
        } catch {
            errorMessage = "Could not import that backup: \(error.localizedDescription)"
            return nil
        }
    }

    /// Panel + restore for a backed-up report log (`.sqlite`).
    @discardableResult
    func importReportBackupInteractive() -> Int? {
        guard let url = chooseBackupFile(kind: .reports) else { return nil }
        do {
            try database.restore(from: url)
            refreshSetupState()
            append(log: "Restored \(reportCount) net report"
                   + "\(reportCount == 1 ? "" : "s") from \(url.lastPathComponent).")
            return reportCount
        } catch {
            errorMessage = "Could not import that backup: \(error.localizedDescription)"
            return nil
        }
    }

    private func chooseBackupFile(kind: DatabaseKind) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.allowsOtherFileTypes = true
        panel.message = "Choose a backed-up \(kind.rawValue.lowercased()) database "
            + "(.sqlite). Its contents will replace what is here now."
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Panel + import for the net report log CSV. Returns rows imported.
    @discardableResult
    func importReportCSVInteractive() -> Int? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsOtherFileTypes = true
        panel.message = "Choose a message_index.csv (original format) to import."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let count = try database.importCSV(from: url)
            append(log: "Imported \(count) net report\(count == 1 ? "" : "s") from \(url.lastPathComponent).")
            refreshSetupState()
            return count
        } catch {
            errorMessage = "Report import failed: \(error.localizedDescription)"
            return nil
        }
    }

    var totalCheckins: Int { checkIns.count }

    var isSignedIn: Bool { client != nil }

    // MARK: - QRZ credentials

    /// Sign in from the Keychain (or `QRZ_USERNAME`/`QRZ_PASSWORD`) if possible;
    /// otherwise ask the operator for their QRZ login.
    private func restoreCredentials() {
        if let saved = KeychainStore.load() {
            client = QRZClient(credentials: saved, session: urlSession)
            qrzUsername = saved.username
            credentialsAreSaved = true
        } else if let env = QRZCredentials.fromEnvironment() {
            client = QRZClient(credentials: env, session: urlSession)
            qrzUsername = env.username
        } else {
            needsCredentials = true
        }
    }

    /// Verify a QRZ login and adopt it for this session, optionally saving it to
    /// the Keychain. Returns true when QRZ accepted the credentials.
    func signIn(username: String, password: String, saveToKeychain: Bool) async -> Bool {
        let user = username.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, !password.isEmpty else {
            errorMessage = "Enter both your QRZ user name and password."
            return false
        }

        isBusy = true
        defer { isBusy = false }

        let credentials = QRZCredentials(username: user, password: password)
        let candidate = QRZClient(credentials: credentials, session: urlSession)
        do {
            try await candidate.login()
        } catch {
            errorMessage = "QRZ sign-in failed: \(error.localizedDescription)"
            return false
        }

        client = candidate
        qrzUsername = user
        needsCredentials = false
        credentialsAreSaved = false

        if saveToKeychain {
            do {
                try KeychainStore.save(credentials)
                credentialsAreSaved = true
                append(log: "Signed in to QRZ as \(user); credentials saved to your Keychain.")
            } catch {
                errorMessage = "Signed in, but saving to the Keychain failed: "
                    + error.localizedDescription
            }
        } else {
            append(log: "Signed in to QRZ as \(user) for this session.")
        }
        return true
    }

    /// Show the QRZ sign-in sheet (File ▸ QRZ Account…).
    func presentCredentialsPrompt() {
        needsCredentials = true
    }

    /// Dismiss the sign-in sheet without signing in.
    func dismissCredentialsPrompt() {
        needsCredentials = false
    }

    /// Forget the stored QRZ login and sign out of this session.
    func signOutAndForgetCredentials() {
        KeychainStore.remove()
        client = nil
        qrzUsername = nil
        credentialsAreSaved = false
        needsCredentials = true
        append(log: "Signed out of QRZ; saved credentials removed from the Keychain.")
    }

    // MARK: - Database lifecycle

    private func openDatabase(at folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dbURL = folder.appendingPathComponent(DataFolder.reportsFile)
        let usersURL = folder.appendingPathComponent(DataFolder.operatorsFile)
        do {
            database = try NetDatabase(path: dbURL.path)
            userDatabase = try UserDatabase(path: usersURL.path)
            databaseError = nil
        } catch {
            databaseError = "Could not open the databases in \(folder.path): "
                + "\(error.localizedDescription) Using temporary in-memory databases — "
                + "changes will not be saved."
            database = (try? NetDatabase(path: ":memory:")) ?? database
            userDatabase = (try? UserDatabase(path: ":memory:")) ?? userDatabase
        }
        refreshSetupState()
    }

    /// Re-read everything derived from the databases. Called after any change.
    private func refreshSetupState() {
        refreshCounts()
        // Reuse the count just taken instead of running another COUNT(*).
        // Not while running on the in-memory fallback: the real log couldn't be
        // opened, and a starting number entered into a throwaway database would
        // be silently lost — the banner explaining the failure is the prompt.
        needsDatabaseSetup = databaseError == nil && reportCount == 0 && !database.isSetupDone()
    }

    // MARK: Choosing a database

    /// Open the databases in `folder` and use it from now on. What was open
    /// before stays open when that fails.
    @discardableResult
    func useDatabase(at folder: URL) -> Bool {
        do {
            let reports = try NetDatabase(path: folder.appendingPathComponent(DataFolder.reportsFile).path)
            let operators = try UserDatabase(path: folder.appendingPathComponent(DataFolder.operatorsFile).path)
            // Into the directory it was typed in. Text that can't be saved there
            // mustn't go into another, but when this is the same one opened
            // again, as after its drive was away, it can be saved now.
            let problem = commitOperatorEdits()
            if problem != nil, folder.standardizedFileURL.path != outputDirectory.standardizedFileURL.path {
                errorMessage = problem
                dropOperatorEdits()
            }
            database = reports
            userDatabase = operators
            commitOperatorEdits()
        } catch {
            errorMessage = "Could not open the database in \(folder.path): \(error.localizedDescription)"
            return false
        }
        remember(outputDirectory)
        remember(folder)
        outputDirectory = folder
        defaults.set(folder, forKey: Self.dataFolderKey)
        databaseError = nil
        needsDatabaseChoice = false
        refreshSetupState()
        append(log: "Using the database in \(folder.path).")
        return true
    }

    private func remember(_ folder: URL) {
        let folder = folder.standardizedFileURL
        recentFolders = Array(([folder] + recentFolders.filter { $0.path != folder.path }).prefix(6))
        defaults.set(recentFolders.map(\.path), forKey: Self.recentFoldersKey)
    }

    /// Something to confirm before a folder without databases is used.
    enum DatabaseOffer: Equatable {
        case startEmpty(URL)
        case useBackups(DataFolder.Backups, URL)
    }

    /// Use a folder the operator picked, after checking it is what they meant:
    /// a wrong folder should not quietly become a new, empty database.
    @discardableResult
    func pickDatabase(at folder: URL, confirm: @MainActor (DatabaseOffer) -> Bool = NetSession.ask) -> Bool {
        switch DataFolder.inspect(folder) {
        case .databases:
            return useDatabase(at: folder)
        case .empty:
            guard needsFirstRunSetup || confirm(.startEmpty(folder)) else { return false }
            return useDatabase(at: folder)
        case .backups(let backups):
            guard confirm(.useBackups(backups, folder)) else { return false }
            do {
                try DataFolder.makeDatabases(from: backups, in: folder)
            } catch {
                errorMessage = "Those backups could not be used: \(error.localizedDescription)"
                return false
            }
            return useDatabase(at: folder)
        case .readOnly:
            errorMessage = "Nothing can be saved in \(folder.path), so it can't be used directly. "
                + "Copy the folder somewhere you can write to, then choose the copy."
            return false
        case .unavailable:
            errorMessage = "\(folder.path) isn't there. If it is on another drive or a share, connect it first."
            return false
        }
    }

    static func ask(_ offer: DatabaseOffer) -> Bool {
        let alert = NSAlert()
        switch offer {
        case .startEmpty(let folder):
            alert.messageText = "There is no Net Report database in “\(folder.lastPathComponent)”."
            alert.informativeText = "Start a new, empty one there?"
            alert.addButton(withTitle: "Start Empty")
        case .useBackups(let backups, let folder):
            alert.messageText = "“\(folder.lastPathComponent)” has backup copies, but no database in use."
            alert.informativeText = "Set up a database there from the newest ones? The backup files "
                + "themselves are not changed.\n\n"
                + "Operators: \(backups.operators?.lastPathComponent ?? "none found, so starts empty")\n"
                + "Reports: \(backups.reports?.lastPathComponent ?? "none found, so starts empty")"
            alert.addButton(withTitle: "Use These Backups")
        }
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - First-run setup

    func importCSV(from url: URL) {
        do {
            let count = try database.importCSV(from: url)
            append(log: "Imported \(count) report\(count == 1 ? "" : "s") from \(url.lastPathComponent).")
            refreshSetupState()
        } catch {
            errorMessage = "CSV import failed: \(error.localizedDescription)"
        }
    }

    func applyStartingNumber(_ number: Int) {
        do {
            try database.setStartingNumber(number)
            append(log: "Starting message number set to \(number).")
            refreshSetupState()
        } catch {
            errorMessage = "Could not set starting number: \(error.localizedDescription)"
        }
    }

    /// Dismiss setup without importing or choosing a number (defaults to 1).
    func skipSetup() {
        try? database.markSetupDone()
        refreshSetupState()
    }

    // MARK: - Operator setup

    func startNet() async {
        // Return in the call sign field reaches here even while the first
        // Start Net is still waiting on QRZ.
        guard !netStarted, !isBusy else { return }
        let call = operatorCallSign.trimmingCharacters(in: .whitespaces).uppercased()
        guard !call.isEmpty else {
            errorMessage = "Enter your call sign first."
            return
        }
        operatorCallSign = call

        // Local directory first, then QRZ — the editor's own precedence, so a
        // known operator starts the net with no network at all.
        let net = netID
        var entry = userDatabase.find(callSign: call)
        if entry?.hasStationDetails != true {
            isBusy = true
            let answer = await askQRZ(call)
            isBusy = false
            guard netID == net else { return }
            switch answer {
            case .found(let record):
                storeDirectoryInfo(record, as: call)
                entry = userDatabase.find(callSign: call) ?? UserEntry(record: record)
            case .miss:
                errorMessage = client == nil
                    ? "Not signed in to QRZ — starting the net with placeholder details. "
                        + "Edit your check-in to fill them in."
                    : "Couldn't look up \(call) on QRZ — starting the net anyway; "
                        + "edit your entry to fill in the details."
            }
        }
        operatorRecord = entry.flatMap { $0.hasStationDetails ? $0.record : nil }
        // The directory's nickname and notes come along either way: they are
        // what net control reads out about each station.
        var seed = CheckIn(entry: entry ?? UserEntry(callSign: call, name: ""))
        if operatorRecord == nil {
            seed.firstName = "Unknown"; seed.city = "Unknown"; seed.county = "Unknown"
        }
        checkIns = [seed]
        netStarted = true
        append(log: "Net started. Operator \(call) checked in.")
    }

    /// The operator's record for the NTS form. Read from the directory at
    /// report time, so correcting your own entry mid-net (or on a later net)
    /// reaches the form instead of the details captured at Start Net.
    private var currentOperatorRecord: HamRecord? {
        userDatabase.find(callSign: operatorCallSign)
            .flatMap { $0.hasStationDetails ? $0.record : nil } ?? operatorRecord
    }

    // MARK: - Taking check-ins

    /// Ask QRZ about a call sign, without storing the answer: a row being typed
    /// may pass through other people's call signs on the way to the right one.
    private func askQRZ(_ call: String) async -> CheckInBatch.QRZAnswer {
        guard let client else { return .miss("Not in your directory, and you are not signed in to QRZ.") }
        do {
            guard let record = try await client.lookup(callSign: call) else {
                return .miss("No QRZ record found for \(call).")
            }
            return .found(record)
        } catch {
            return .miss("Lookup failed: \(error.localizedDescription)")
        }
    }

    private func makeBatch(editing row: (id: CheckIn.ID, row: CheckInBatch.Row)? = nil) -> CheckInBatch {
        CheckInBatch(directory: { [weak self] in self?.currentEntry(for: $0) },
                     qrz: { [weak self] in await self?.askQRZ($0) ?? .miss("") },
                     editing: row)
    }

    /// An operator's directory entry, with anything still being typed into it.
    private func currentEntry(for call: String) -> UserEntry? {
        // Not again if it has just failed: that can mean a wait each time.
        if operatorEditProblem == nil { commitOperatorEdits() }
        return userDatabase.find(callSign: call)
    }

    /// True when a station has already been logged tonight.
    func isCheckedIn(_ call: String) -> Bool { checkIns.contains { $0.callSign == call } }

    func presentAddCheckIn() {
        batch.refillFromDirectory()
        checkInPage = .entry
    }

    /// Close the check-in window. What was typed is kept for next time.
    func closeCheckIns() { checkInPage = nil }

    /// Break: show everyone taken down since the last one, so net control can
    /// recognize them before they are submitted. With nobody waiting, it is
    /// simply logged.
    func takeBreak() {
        guard !batch.entered.isEmpty else {
            logBreak()
            checkInPage = nil
            return
        }
        guard hasEveryCallSign(batch) else { return }
        checkInPage = .summary
    }

    /// Submit: log everyone on the summary page, then the break. The window goes
    /// back to an empty spreadsheet for the next round, or closes.
    func submitCheckIns(thenClose: Bool = false) async {
        guard !isSubmitting, hasEveryCallSign(batch) else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let net = netID
        await batch.finishLookups()
        guard netID == net else { return }
        logBatch()
        logBreak()
        checkInPage = thenClose ? nil : .entry
    }

    private func logBatch() {
        var seen: Set<String> = []
        saveTogether {
            for row in batch.entered where !row.normalizedCall.isEmpty {
                guard seen.insert(row.normalizedCall).inserted else {
                    append(log: "Skipped a second entry for \(row.normalizedCall).")
                    continue
                }
                log(row)
            }
        }
        batch.clear()
    }

    /// Save several operators in one go. False when they couldn't be.
    @discardableResult
    private func saveTogether(_ saves: () -> Void) -> Bool {
        // On its own, and first: what follows may be undone, and is newer.
        commitOperatorEdits()
        do {
            try userDatabase.together(saves)
            return true
        } catch {
            errorMessage = "Could not save to the operator directory: \(error.localizedDescription)"
            refreshOperatorCount()          // it was counted as they went in
            return false
        }
    }

    private func hasEveryCallSign(_ batch: CheckInBatch) -> Bool {
        guard let row = batch.rowMissingCallSign else { return true }
        errorMessage = batch.editing == nil
            ? "Row \(row) has details but no call sign. Add one, or remove the row."
            : "A call sign is required."
        return false
    }

    // MARK: Changing a logged check-in

    func presentEditCheckIn(id: UUID) {
        guard let checkIn = checkIns.first(where: { $0.id == id }) else { return }
        edit = makeBatch(editing: (id, CheckInBatch.Row(
            editing: checkIn, isReceivingStation: isReceivingStation(checkIn.callSign))))
    }

    func cancelEdit() { edit = nil }

    func saveEdit() async {
        guard let edit, let id = edit.editing, !isSubmitting, hasEveryCallSign(edit) else { return }
        guard edit.waitingCount == 1 else {
            errorMessage = "A call sign is required."
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        let net = netID
        await edit.finishLookups()
        guard netID == net, self.edit === edit, let row = edit.rows.first else { return }
        log(row, replacing: id)
        self.edit = nil
    }

    private func isReceivingStation(_ call: String) -> Bool {
        !call.isEmpty && call.caseInsensitiveCompare(receivingStation) == .orderedSame
    }

    // MARK: Logging

    /// Save what a row adds to the operator directory. Returns the details as the
    /// row shows them, and whether saving worked.
    ///
    /// A call sign nothing is known about is only written when that was the
    /// point (`evenIfBare`); a check-in alone doesn't put one in the directory.
    @discardableResult
    private func saveDetails(of row: CheckInBatch.Row, evenIfBare: Bool = false) -> (entry: UserEntry, isSaved: Bool) {
        func cell(_ field: CheckInBatch.Field) -> String {
            row[keyPath: field.keyPath].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let call = row.normalizedCall
        let known = currentEntry(for: call)
        let entry = UserEntry(
            callSign: call,
            name: .fullName(cell(.firstName), cell(.lastName)),
            firstName: cell(.firstName), lastName: cell(.lastName), nickname: cell(.nickname),
            street: row.street.isEmpty ? known?.street ?? "" : row.street,
            city: cell(.city), county: cell(.county), state: cell(.state), notes: cell(.notes))
        if evenIfBare || known != nil || entry.hasStationDetails || !entry.nickname.isEmpty || !entry.notes.isEmpty {
            do {
                try storeOperator(known.map(row.updating) ?? entry, isNew: known == nil)
            } catch {
                errorMessage = "Could not save to the operator directory: \(error.localizedDescription)"
                return (entry, false)
            }
        }
        return (entry, true)
    }

    /// Add a row to the net, or replace a check-in with it, and save the
    /// operator's details to the directory.
    private func log(_ row: CheckInBatch.Row, replacing id: CheckIn.ID? = nil) {
        let call = row.normalizedCall
        let entry = saveDetails(of: row).entry

        let index = id.flatMap { id in checkIns.firstIndex { $0.id == id } }
        // Editing a row must not silently un-tick an announcement already read.
        let alreadyRead = index.map { checkIns[$0].announcementCompleted } ?? false
        let checkIn = CheckIn(
            id: id ?? UUID(), callSign: call, firstName: entry.firstName, lastName: entry.lastName,
            nickname: entry.nickname, city: entry.city, county: entry.county, state: entry.state,
            notes: entry.notes, hasAnnouncement: row.hasAnnouncement,
            announcementCompleted: row.hasAnnouncement && alreadyRead)

        if let index {
            let previous = checkIns[index].callSign
            checkIns[index] = checkIn
            append(log: previous == call ? "Edited \(checkIn.logLine)" : "Edited \(previous) → \(checkIn.logLine)")
        } else {
            checkIns.append(checkIn)
            append(log: checkIn.logLine)
        }

        if row.isReceivingStation {
            receivingStation = call
            receivingNickname = entry.nickname
            append(log: "NTS receiving station set to \(call).")
        } else if index != nil, isReceivingStation(call) {
            // The box is shown ticked for the receiving station's own row, so
            // unticking it there must actually un-set it.
            receivingStation = ""
            receivingNickname = ""
            append(log: "\(call) is no longer the NTS receiving station.")
        }
    }

    func deleteCheckIns(ids: Set<UUID>) {
        let removed = checkIns.filter { ids.contains($0.id) }.map(\.callSign)
        checkIns.removeAll { ids.contains($0.id) }
        if !removed.isEmpty {
            append(log: "Deleted \(removed.joined(separator: ", ")).")
        }
    }

    private static let breakLine = "--- BREAK ---"

    /// Log a net break, as the original CLI's `break` command did.
    func logBreak() {
        // Submit logs the break too, so Break on the empty spreadsheet after it
        // is only on the way out.
        guard log.last != Self.breakLine else { return }
        append(log: Self.breakLine)
    }

    /// Stations flagged as having an announcement or QST to read.
    var announcements: [CheckIn] {
        checkIns.filter(\.hasAnnouncement)
    }

    /// Announcements still waiting to be read on the air.
    /// Counted directly off `checkIns` — building the filtered array first just
    /// to count it allocated on every redraw of the badge.
    var pendingAnnouncementCount: Int {
        checkIns.count { $0.hasAnnouncement && !$0.announcementCompleted }
    }

    /// Tick an announcement off (or back on) as it is read during the net.
    func setAnnouncementCompleted(id: UUID, _ completed: Bool) {
        guard let index = checkIns.firstIndex(where: { $0.id == id }),
              checkIns[index].announcementCompleted != completed else { return }
        checkIns[index].announcementCompleted = completed
        let call = checkIns[index].callSign
        append(log: completed
               ? "✓ Announcement read for \(call)."
               : "Announcement for \(call) marked not yet read.")
    }

    // MARK: - Database management (Edit ▸ Databases…)

    /// Which database a management action targets.
    enum DatabaseKind: String, CaseIterable, Identifiable {
        case reports = "Report Log"
        case operators = "Operator Directory"
        var id: String { rawValue }

        var fileName: String {
            switch self {
            case .reports:   return DataFolder.reportsFile
            case .operators: return DataFolder.operatorsFile
            }
        }
    }

    func reportRows() -> [ReportRecord] {
        (try? database.allReports()) ?? []
    }

    func operatorRows() -> [UserEntry] {
        (try? userDatabase.allEntries()) ?? []
    }

    func deleteReport(id: Int64) {
        do {
            try database.deleteReport(id: id)
            refreshReportCounts()   // the count and next message number changed
            // With its row gone the last report can be made again, as after Erase.
            if let last = lastResult, !isLogged(last) { lastResult = nil }
            append(log: "Deleted a report row from the report log.")
        } catch {
            errorMessage = "Delete failed: \(error.localizedDescription)"
        }
    }

    func deleteOperator(callSign: String) {
        do {
            try userDatabase.delete(callSign: callSign)
            dropOperatorEdits(for: callSign)
            append(log: "Removed \(callSign) from the operator directory.")
            refreshOperatorCount()
        } catch {
            errorMessage = "Delete failed: \(error.localizedDescription)"
        }
    }

    // MARK: Editing the directory

    /// Operators being added outside a net. Kept when the window is closed, as
    /// check-ins being taken are.
    @ObservationIgnored private(set) lazy var additions = makeBatch()
    var isAddingOperators = false

    /// Save everyone in the Add Operators grid to the directory only, and leave
    /// an empty grid for more. Returns what is wrong when they can't be saved.
    func saveAdditions() async -> String? {
        guard !isSubmitting else { return nil }
        if let row = additions.rowMissingCallSign { return "Row \(row) has details but no call sign." }
        isSubmitting = true
        defer { isSubmitting = false }
        let directory = userDatabase
        await additions.finishLookups()
        guard directory === userDatabase else { return "The database was changed. Check these, then save again." }
        guard writeAdditions() else {
            // Said beside the grid, so not in a notice on the main window too.
            defer { errorMessage = nil }
            return errorMessage
        }
        return nil
    }

    /// The same at once, as they stand, for quitting. When any can't be saved
    /// they all stay in the grid, rather than be lost, and this is false.
    @discardableResult
    func writeAdditions() -> Bool {
        // The first of a repeated call sign wins, as in a net.
        let repeats = additions.repeats
        var areSaved = true
        let areKept = saveTogether {
            for row in additions.rows where !row.normalizedCall.isEmpty && !repeats.contains(row.id) {
                if !saveDetails(of: row, evenIfBare: true).isSaved { areSaved = false }
            }
        }
        guard areSaved && areKept else { return false }
        additions.clear()
        return true
    }

    // MARK: Leaving with operators still being added

    enum LeavingAnswer { case save, discard, cancel }

    static func askAboutAdditions(_ count: Int) -> LeavingAnswer {
        ask("Save the operators you were adding?",
            "\(count) in Add Operators \(count == 1 ? "hasn't" : "haven't") been saved to the directory yet.")
    }

    static func askAboutDraft(_ call: String) -> LeavingAnswer {
        ask("Save the changes to \(call)?", "They haven't been saved to the directory yet.")
    }

    private static func ask(_ question: String, _ details: String) -> LeavingAnswer {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question
        alert.informativeText = details
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:  return .save
        case .alertSecondButtonReturn: return .discard
        default:                       return .cancel
        }
    }

    /// Whether to go ahead and quit. Discarding clears nothing: they go with the
    /// app, and are still there if it doesn't quit after all.
    func mayGiveUpAdditions(ask: @MainActor (Int) -> LeavingAnswer = NetSession.askAboutAdditions) -> Bool {
        guard additions.enteredCount > 0 else { return true }
        switch ask(additions.enteredCount) {
        case .save:
            if let row = additions.rowMissingCallSign {
                errorMessage = "Row \(row) in Add Operators has details but no call sign. Add one, or remove the row."
                return false
            }
            return writeAdditions()
        case .discard: return true
        case .cancel:  return false
        }
    }

    // MARK: Cells being typed in

    struct DirectoryCell: Hashable {
        var call: String
        var field: CheckInBatch.Field
    }

    /// Text typed into cells of the directory and not saved yet: the one being
    /// typed in, and any that couldn't be saved. Written when a cell is left
    /// rather than at every key, and not observed: only that cell shows it.
    @ObservationIgnored private var operatorEdits: [DirectoryCell: String] = [:]
    /// Why some of those couldn't be saved. They are tried again with the next.
    private(set) var operatorEditProblem: String?

    func holdOperatorEdit(_ text: String, in cell: DirectoryCell) {
        if operatorEditProblem == nil, operatorEdits.keys.contains(where: { $0 != cell }) { commitOperatorEdits() }
        operatorEdits[cell] = text
    }

    func heldText(in cell: DirectoryCell) -> String? { operatorEdits[cell] }

    /// Save what has been typed in the directory. Safe to call at any time.
    /// Returns what went wrong, if anything did; the text is then kept.
    @discardableResult
    func commitOperatorEdits() -> String? {
        guard !operatorEdits.isEmpty else { return nil }
        var problem: String?
        for (cell, text) in operatorEdits {
            do {
                try saveOperatorEdit(text, in: cell)
                operatorEdits[cell] = nil
            } catch {
                problem = "Could not save the \(cell.field.title.lowercased()) typed for \(cell.call): \(error.localizedDescription)"
                break           // the rest would fail, or wait, just the same
            }
        }
        if problem != operatorEditProblem { operatorEditProblem = problem }
        return problem
    }

    private func saveOperatorEdit(_ text: String, in cell: DirectoryCell) throws {
        // Read afresh: a check-in may have changed the rest of the row since. An
        // operator who has been deleted has nothing to save to.
        guard var entry = try userDatabase.storedEntry(callSign: cell.call) else { return }
        (entry.firstName, entry.lastName) = entry.splitName
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard entry[keyPath: cell.field.entryKeyPath] != text else { return }
        entry[keyPath: cell.field.entryKeyPath] = text
        entry.name = .fullName(entry.firstName, entry.lastName)
        try storeOperator(entry, isNew: false)
    }

    /// Forget what was typed: for one operator, or everyone.
    private func dropOperatorEdits(for call: String? = nil) {
        operatorEdits = call.map { call in operatorEdits.filter { $0.key.call != call } } ?? [:]
        if operatorEdits.isEmpty { operatorEditProblem = nil }
    }

    /// The directory's entry for an operator, to be edited as a whole.
    func operatorToEdit(_ call: String) -> OperatorDraft? {
        commitOperatorEdits()
        guard var original = userDatabase.find(callSign: call) else { return nil }
        // Entries made by hand or from a CSV may only have the name as a whole.
        (original.firstName, original.lastName) = original.splitName
        var draft = OperatorDraft(original: original, entry: original)
        // Text that couldn't be saved is a change like any other.
        for (cell, text) in operatorEdits where cell.call == call { draft.entry[keyPath: cell.field.entryKeyPath] = text }
        return draft
    }

    /// Fill in a saved operator again from QRZ, keeping the nickname and notes.
    /// Returns what went wrong, if anything did.
    func refreshOperator(_ call: String) async -> String? {
        let directory = userDatabase
        commitOperatorEdits()
        let before: UserEntry
        do {
            guard let entry = try directory.storedEntry(callSign: call) else { return nil }     // just deleted
            before = entry
        } catch {
            return "Could not read \(call) from the directory: \(error.localizedDescription)"
        }
        switch await askQRZ(call) {
        case .found(var record):
            record.callSign = call          // see storeDirectoryInfo
            do {
                commitOperatorEdits()
                // Another database may have been opened, or the operator deleted.
                guard directory === userDatabase,
                      let now = try directory.storedEntry(callSign: call) else { return nil }
                // What was typed while QRZ was being asked is left alone.
                if now.splitName != before.splitName { record.name = "" }
                if now.street != before.street { record.street = "" }
                if now.city != before.city { record.city = "" }
                if now.county != before.county { record.county = "" }
                if now.state != before.state { record.state = "" }
                try directory.saveDirectoryInfo(record)
            } catch {
                return "Could not save \(call): \(error.localizedDescription)"
            }
            refreshOperatorCount()
            return nil
        case .miss(let why):
            return why
        }
    }

    /// An operator as they were opened in Edit All Details, and as they are now.
    struct OperatorDraft: Equatable, Identifiable {
        let original: UserEntry
        var entry: UserEntry
        var id: String { original.callSign }
        var isChanged: Bool { entry != original }
    }

    /// Save what was changed in Edit All Details, and only that: the rest may
    /// have been changed somewhere else since it was opened.
    @discardableResult
    func saveOperator(_ draft: OperatorDraft) -> Bool {
        // Text that a cell couldn't save is in the draft, or was taken out of it.
        let held = operatorEdits.filter { $0.key.call == draft.id }
        dropOperatorEdits(for: draft.id)
        let (old, new) = (draft.original, draft.entry)
        var entry = userDatabase.find(callSign: new.callSign) ?? new
        if (new.firstName, new.lastName) != (old.firstName, old.lastName) {
            (entry.firstName, entry.lastName) = (new.firstName, new.lastName)
            entry.name = .fullName(new.firstName, new.lastName)
        }
        for part in [\UserEntry.nickname, \.street, \.city, \.county, \.state, \.notes] where new[keyPath: part] != old[keyPath: part] {
            entry[keyPath: part] = new[keyPath: part]
        }
        let isSaved = saveOperator(entry)
        if !isSaved { operatorEdits.merge(held) { $1 } }
        return isSaved
    }

    /// Save a whole directory entry.
    @discardableResult
    func saveOperator(_ entry: UserEntry) -> Bool {
        do {
            try storeOperator(entry)
            // Anything typed for them that still couldn't be saved is older.
            dropOperatorEdits(for: entry.callSign)
            append(log: "Updated \(entry.callSign) in the operator directory.")
            return true
        } catch {
            errorMessage = "Save failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Changes made in Edit All Details and not saved yet, for quitting to ask
    /// about. Not observed: only that window shows them.
    @ObservationIgnored var operatorDraft: OperatorDraft?

    /// Whether to go ahead and quit with those.
    func mayGiveUpOperatorDraft(ask: @MainActor (String) -> LeavingAnswer = NetSession.askAboutDraft) -> Bool {
        guard let draft = operatorDraft, draft.isChanged else { return true }
        switch ask(draft.entry.callSign) {
        case .save:    return saveOperator(draft)
        case .discard: return true
        case .cancel:  return false
        }
    }

    /// Back up either database to a file the user picks.
    /// Returns true only when a backup was actually written.
    @discardableResult
    func backupDatabase(_ kind: DatabaseKind) -> Bool {
        // Clicking a button doesn't leave the cell being typed in.
        if kind == .operators, let problem = commitOperatorEdits() {
            errorMessage = problem
            return false
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.allowsOtherFileTypes = true
        let tag = kind == .reports ? "reports" : "users"
        panel.nameFieldStringValue = "netreport-\(tag)-\(NetReportBuilder.timestampToken()).sqlite"
        panel.message = "Save a backup copy of the \(kind.rawValue.lowercased())."
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            switch kind {
            case .reports:   try database.backup(to: url)
            case .operators: try userDatabase.backup(to: url)
            }
            append(log: "\(kind.rawValue) backed up to \(url.path).")
            return true
        } catch {
            errorMessage = "Backup failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Warn, offer a backup, then erase the chosen database.
    func confirmAndErase(_ kind: DatabaseKind) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Erase the \(kind.rawValue.lowercased())?"
        alert.informativeText = kind == .reports
            ? "This permanently deletes all logged net reports and resets the starting "
              + "number. Your operator directory is stored separately and will not be "
              + "affected. This cannot be undone."
            : "This permanently deletes every saved operator, including nicknames and "
              + "notes. Your report log is stored separately and will not be "
              + "affected. This cannot be undone."
        alert.addButton(withTitle: "Back Up, then Erase")
        alert.addButton(withTitle: "Erase Without Backup")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            // "Back up, then erase" means exactly that: a cancelled save panel
            // or a failed copy leaves the database alone.
            guard backupDatabase(kind) else {
                append(log: "Erase cancelled — no backup was made.")
                return
            }
            erase(kind)
        case .alertSecondButtonReturn:
            erase(kind)
        default:
            break
        }
    }

    private func erase(_ kind: DatabaseKind) {
        do {
            switch kind {
            case .reports:
                try database.eraseAll()
                lastResult = nil
                refreshSetupState()
            case .operators:
                try userDatabase.eraseAll()
                dropOperatorEdits()
                refreshOperatorCount()
            }
            append(log: "\(kind.rawValue) erased.")
        } catch {
            errorMessage = "Erase failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Report

    /// Close Net: ask how much additional traffic was passed, before anything is
    /// printed. Not until the report would be complete, though.
    func presentCloseNet() {
        guard edit == nil else {
            errorMessage = "Save or cancel the check-in you are changing first."
            return
        }
        guard batch.entered.isEmpty else {
            errorMessage = "Some check-ins haven't been submitted yet. Submit or remove them first, "
                + "so the report is complete."
            takeBreak()
            return
        }
        guard !receivingStation.trimmingCharacters(in: .whitespaces).isEmpty else {
            errorMessage = "Enter the station receiving the net report, or tick NTS on its check-in."
            return
        }
        checkInPage = nil           // empty, and it would hide the question
        isClosingNet = true
    }

    func cancelClosing() {
        isClosingNet = false
        afterClosing = nil
    }

    /// Close Net First: the same question as the Close Net button, and `next`
    /// follows once the reports are saved. When something is missing it says
    /// what, and `next` is called off.
    func closeNet(then next: NextStep) {
        afterClosing = next
        guard !isGeneratingReport else { return }       // being closed already
        presentCloseNet()
        if !isClosingNet { afterClosing = nil }
    }

    /// The answer to that question: create the reports with it. When the net was
    /// already reported, the answer also says whose message number to use.
    func closeNet(additionalTraffic: Int, numbering: MessageNumbering = .keep) async {
        guard !isGeneratingReport else { return }       // a double click
        self.additionalTraffic = min(max(additionalTraffic, Self.trafficRange.lowerBound), Self.trafficRange.upperBound)
        isClosingNet = false
        let saved = await generateReport(numbering: numbering)
        guard let next = afterClosing else { return }
        afterClosing = nil
        guard saved else { return }                     // the reason is on screen
        // Both ask again if the net changed while the report was being made.
        switch next {
        case .quit:   quit()
        case .newNet: startNewNet()
        }
    }

    /// Write the check-in list and net report PDFs and log the message, or
    /// update the one this net already has. False when that couldn't be done.
    @discardableResult
    func generateReport(numbering: MessageNumbering = .keep) async -> Bool {
        guard !isGeneratingReport else { return false }
        if numbering == .keep, let last = lastResult, reportStillStands(last) {
            errorMessage = "Nothing has changed since message #\(last.messageNumber) was saved, "
                + "so no new report was made."
            return true
        }
        isGeneratingReport = true
        defer { isGeneratingReport = false }
        commitOperatorEdits()                           // the form is made from the directory

        let receiver = receivingStation.trimmingCharacters(in: .whitespaces).uppercased()
        guard !receiver.isEmpty else {
            errorMessage = "Enter the station receiving the NTS form."
            return false
        }
        receivingStation = receiver

        // The report is of the net as it stood when it was closed. The
        // lookup below can take a while, and anything changed during it must
        // still count as unsaved afterwards.
        let net = netID
        let snapshot = currentFingerprint
        let checkIns = checkIns, nickname = receivingNickname, traffic = trafficTotal

        isBusy = true
        defer { isBusy = false }

        // The receiving station is normally one of tonight's check-ins, already
        // in the directory — so try local first rather than always paying for a
        // QRZ round trip (which can stall 20s on a bad connection). Only use the
        // local copy when it has a surname, since that's what the nickname
        // substitution on the radiogram needs.
        // A full local record (with a last name for the form's address line)
        // needs no network. Otherwise ask QRZ, and if it has nothing either,
        // use whatever the directory does hold rather than printing nothing.
        let local = userDatabase.find(callSign: receiver)
        var receivingRecord = local.flatMap { $0.lastName.isEmpty ? nil : $0.record }
        if receivingRecord == nil, let client,
           let fetched = (try? await client.lookup(callSign: receiver)) ?? nil {
            storeDirectoryInfo(fetched, as: receiver)
            receivingRecord = fetched
        }
        guard netID == net else { return false }
        receivingRecord = receivingRecord ?? local.flatMap { $0.hasStationDetails ? $0.record : nil }
        // A missing record is non-fatal: the form still prints, using the call
        // sign (and nickname, if given) alone.

        let earlier = numbering == .keep ? replaceableReport : nil
        do {
            let result = try NetReportBuilder.generate(
                userCallSign: operatorCallSign,
                userRecord: currentOperatorRecord,
                receivingStation: receiver,
                receivingRecord: receivingRecord,
                receivingNickname: nickname,
                checkIns: checkIns,
                trafficMessages: traffic,
                outputDirectory: outputDirectory,
                checkinListDirectory: checkinListDirectoryOverride,
                netReportsDirectory: netReportsDirectoryOverride,
                database: database,
                replacing: earlier
            )
            lastResult = result
            reportedFingerprint = snapshot
            append(log: "Check-in list saved to \(result.checkinListURL.path)")
            append(log: "Net report saved to \(result.netReportURL.path)")
            append(log: "Message #\(result.messageNumber) \(earlier == nil ? "logged" : "updated")"
                   + " · \(result.totalCheckins) check-ins.")
            logBackups(of: earlier, in: result)
            refreshSetupState()
            return true
        } catch {
            errorMessage = "Failed to generate report: \(error.localizedDescription)"
            return false
        }
    }

    /// Say what became of the PDFs a correction replaced.
    private func logBackups(of earlier: NetReportResult?, in result: NetReportResult) {
        guard let earlier else { return }
        for backup in result.backups { append(log: "Original kept as \(backup.lastPathComponent)") }
        for original in [earlier.checkinListURL, earlier.netReportURL]
        where original != result.checkinListURL && original != result.netReportURL
            && FileManager.default.fileExists(atPath: original.path) {
            append(log: "Could not rename the original, so it is still \(original.lastPathComponent)")
        }
    }

    func openCheckinList() {
        guard let url = lastResult?.checkinListURL else { return }
        NSWorkspace.shared.open(url)
    }

    func openNetReport() {
        guard let url = lastResult?.netReportURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// Everything that ends up in a report. Two reports with equal fingerprints
    /// are the same report.
    struct ReportFingerprint: Equatable {
        var rows: [[String]]
        var receivingStation: String
        var receivingNickname: String
        var trafficMessages: Int
    }

    /// What a report generated right now would contain.
    var currentFingerprint: ReportFingerprint {
        ReportFingerprint(
            rows: checkIns.map(\.tableRow),
            receivingStation: receivingStation.trimmingCharacters(in: .whitespaces).uppercased(),
            receivingNickname: receivingNickname.trimmingCharacters(in: .whitespaces),
            trafficMessages: trafficTotal)
    }

    /// What the last report this net generated contained.
    private var reportedFingerprint: ReportFingerprint?

    /// True when making another report would only repeat `last`: same content,
    /// same folders, and both of its files still there.
    private func reportStillStands(_ last: NetReportResult) -> Bool {
        func isFiled(_ url: URL, in folder: URL) -> Bool {
            url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
                && FileManager.default.fileExists(atPath: url.path)
        }
        return currentFingerprint == reportedFingerprint
            && isFiled(last.checkinListURL, in: checkinListDirectory)
            && isFiled(last.netReportURL, in: netReportsDirectory)
    }

    /// Guards against a second report starting while one is in flight — two
    /// clicks would otherwise log two messages.
    private var isGeneratingReport = false

    /// True when giving up the net now would lose work: check-ins are logged and
    /// the last report (if any) no longer matches them, or something typed
    /// hasn't been submitted.
    ///
    /// Compared by content rather than "has a report been made": check-ins
    /// added after a report was made used to be silently discarded on quit,
    /// because one report had already been made.
    var hasUnsavedNet: Bool {
        netStarted && (batch.enteredCount > 0 || hasUnsavedEdit
                       || !checkIns.isEmpty && currentFingerprint != reportedFingerprint)
    }

    /// A logged check-in opened for changing, and changed, but not saved.
    private var hasUnsavedEdit: Bool {
        guard let edit, let row = edit.rows.first,
              let checkIn = checkIns.first(where: { $0.id == edit.editing }) else { return false }
        return row.contents != CheckInBatch.Row(
            editing: checkIn, isReceivingStation: isReceivingStation(checkIn.callSign)).contents
    }

    func revealOutputFolder() {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([outputDirectory])
    }

    // MARK: - Giving up the net

    struct CloseQuestion { var title, details, discard: String }
    enum CloseAnswer { case closeFirst, discard, cancel }

    /// What is asked before giving up a net that hasn't been closed, or has
    /// changed since it was.
    func closeQuestion(before next: NextStep) -> CloseQuestion {
        let (what, doing) = next == .quit ? ("quitting", "Quitting") : ("starting a new net", "Starting a new net")
        let discard = next == .quit ? "Quit Without Saving" : "Start Without Saving"
        let number = nextMessageNumber, n = totalCheckins, waiting = batch.enteredCount
        var count = "\(n) check-in\(n == 1 ? "" : "s")"
        if waiting > 0 { count += " and \(waiting) more not yet submitted" }

        guard let last = replaceableReport else {
            return CloseQuestion(
                title: "Close the net before \(what)?",
                details: "The net has \(count) and has not been closed.\n\n"
                    + "Closing it saves the NTS form and the check-in list as message #\(number). \(doing) without "
                    + "saving keeps neither, and #\(number) stays the next message number.",
                discard: discard)
        }
        return CloseQuestion(
            title: "Close the net again before \(what)?",
            details: "The net has changed since message #\(last.messageNumber) was saved. It now has \(count).\n\n"
                + "Closing it again saves the changes, and you can keep #\(last.messageNumber) or use #\(number). "
                + "\(doing) without saving leaves message #\(last.messageNumber) as it was.",
            discard: discard)
    }

    static func ask(_ question: CloseQuestion) -> CloseAnswer {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question.title
        alert.informativeText = question.details
        alert.addButton(withTitle: "Close Net First")
        alert.addButton(withTitle: question.discard).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:  return .closeFirst
        case .alertSecondButtonReturn: return .discard
        default:                       return .cancel
        }
    }

    /// Whether to go ahead with `next` now, asking first if that would lose
    /// work. False also when the net is to be closed first: that has questions
    /// of its own and may wait on QRZ, and `next` follows by itself.
    func mayGiveUpNet(to next: NextStep,
                      ask: @MainActor (CloseQuestion) -> CloseAnswer = NetSession.ask) -> Bool {
        guard hasUnsavedNet else { return true }
        switch ask(closeQuestion(before: next)) {
        case .closeFirst:
            closeNet(then: next)
            return false
        case .discard: return true
        case .cancel:  return false
        }
    }

    /// File ▸ New Net. Clearing a net is as final as quitting, so it asks the
    /// same question first.
    func startNewNet(ask: @MainActor (CloseQuestion) -> CloseAnswer = NetSession.ask) {
        if mayGiveUpNet(to: .newNet, ask: ask) { resetNet() }
    }

    func resetNet() {
        netID = UUID()
        operatorCallSign = ""
        operatorRecord = nil
        netStarted = false
        checkIns = []
        batch.clear()
        checkInPage = nil
        edit = nil
        receivingStation = ""
        receivingNickname = ""
        additionalTraffic = 0
        cancelClosing()
        lastResult = nil
        reportedFingerprint = nil
        log = []
    }

    // MARK: - Interactive panels (used by both the UI and the File menu)

    func chooseDatabaseInteractive() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = outputDirectory
        panel.message = "Choose the folder with the Net Report database: on this Mac, a backup drive, "
            + "a synced folder, or a network share. Reports are saved there too."
        panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url { pickDatabase(at: url) }
    }

    private func append(log line: String) {
        log.append(line)
    }
}

