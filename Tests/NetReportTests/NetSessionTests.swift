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

import Testing
import AppKit
import Foundation
import SwiftUI
import NetReportKit
@testable import NetReport

/// Answers QRZ requests from a table of known stations, optionally holding each
/// lookup until the test releases it — which is how "the operator did something
/// else while a lookup was in flight" gets tested.
final class FakeQRZ: URLProtocol {
    /// `now` is the call sign it answers with, when the station has a new one.
    struct Station { var first = "", last = "", city = "", county = "", state = "", now: String? }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stations: [String: Station] = [:]
    nonisolated(unsafe) private static var held: [() -> Void]?
    nonisolated(unsafe) private static var lookupLog: [String] = []

    static func reset(_ known: [String: Station] = [:]) {
        lock.withLock { stations = known; held = nil; lookupLog = [] }
    }
    static func holdLookups() { lock.withLock { held = [] } }
    static func releaseLookups() {
        let waiting = lock.withLock { () -> [() -> Void] in
            defer { held = nil }
            return held ?? []
        }
        waiting.forEach { $0() }
    }
    static var lookups: [String] { lock.withLock { lookupLog } }
    static var waitingCount: Int { lock.withLock { held?.count ?? 0 } }

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeQRZ.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let form = Self.body(of: request)
        guard let call = form["callsign"] else {
            return respond("<Session><Key>k</Key></Session>")
        }
        let xml: String = Self.lock.withLock {
            Self.lookupLog.append(call)
            guard let s = Self.stations[call] else { return "<Session><Error>Not found: \(call)</Error></Session>" }
            return "<Session><Key>k</Key></Session><Callsign><call>\(s.now ?? call)</call><fname>\(s.first)</fname>"
                + "<name>\(s.last)</name><addr2>\(s.city)</addr2><county>\(s.county)</county>"
                + "<state>\(s.state)</state></Callsign>"
        }
        let wait = Self.lock.withLock { () -> Bool in
            guard Self.held != nil else { return false }
            Self.held?.append { self.respond(xml) }
            return true
        }
        if !wait { respond(xml) }
    }

    private func respond(_ inner: String) {
        let ok = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<QRZDatabase>\(inner)</QRZDatabase>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession hands a protocol the POST body as a stream.
    private static func body(of request: URLRequest) -> [String: String] {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var chunk = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&chunk, maxLength: chunk.count), n > 0 { data.append(chunk, count: n) }
        }
        var form: [String: String] = [:]
        for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { form[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
        }
        return form
    }
}

/// Settings held in memory. A real `UserDefaults` suite leaves a file in
/// ~/Library/Preferences for every test, even once its contents are removed.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func url(forKey key: String) -> URL? { values[key] as? URL }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ url: URL?, forKey key: String) { values[key] = url }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
}

/// Drives `NetSession` the way the windows do, against a throwaway data folder
/// and settings store. Serialized: the fake QRZ is shared. A class so each
/// test's folder is removed again when it finishes.
@Suite("Running a net", .serialized, .timeLimit(.minutes(1)))
@MainActor
final class NetSessionTests {
    private let folder: URL
    private let defaults = MemoryDefaults()

    init() {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NetReportAppTests-\(UUID().uuidString)", isDirectory: true)
        defaults.set(folder, forKey: "dataFolder")
        defaults.set(true, forKey: "hasCompletedFirstRunSetup")
        FakeQRZ.reset(Self.world)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let world: [String: FakeQRZ.Station] = [
        "W7SKW": .init(first: "Nora", last: "Control", city: "Salem", county: "Marion", state: "OR"),
        "K7ABC": .init(first: "Ann", last: "Baker", city: "Portland", county: "Multnomah", state: "OR"),
        "K7DEF": .init(first: "Dee", last: "Fox", city: "Bend", county: "Deschutes", state: "OR"),
        "W1AW": .init(first: "Theodore", last: "Marks", city: "Newington", county: "Hartford", state: "CT"),
    ]

    /// As the app is when it opens: nothing chosen yet.
    private func launched() -> NetSession {
        NetSession(defaults: defaults, urlSession: FakeQRZ.session, restoringLogin: false)
    }

    private func signedOut() -> NetSession {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = launched()
        session.useDatabase(at: folder)
        return session
    }

    /// A data folder with one operator in it.
    private func makeFolder(_ name: String, with call: String) throws -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try UserDatabase(path: url.appendingPathComponent("users.sqlite").path)
            .save(UserEntry(callSign: call, name: "Someone Else", city: "Bend"))
        return url
    }

    private func signedIn() async -> NetSession {
        let session = signedOut()
        _ = await session.signIn(username: "W7SKW", password: "test", saveToKeychain: false)
        return session
    }

    /// Signed in, with the net started and only net control checked in.
    private func runningNet() async -> NetSession {
        let session = await signedIn()
        session.operatorCallSign = "W7SKW"
        await session.startNet()
        return session
    }

    /// Take call signs down in the spreadsheet, as typing them would.
    @discardableResult
    private func type(_ calls: String..., in session: NetSession) -> [CheckInBatch.Row.ID] {
        calls.map { call in
            let row = session.batch.rows.first(where: \.isBlank)!
            session.batch.typeCallSign(call, of: row.id)
            return row.id
        }
    }

    /// Take call signs down, press Break, then Submit.
    private func checkIn(_ calls: String..., to session: NetSession) async {
        for call in calls { type(call, in: session) }
        session.takeBreak()
        await session.submitCheckIns()
    }

    private func stored(_ call: String, in session: NetSession) -> UserEntry? {
        session.operatorRows().first { $0.callSign == call }
    }

    /// Wait for a condition that an in-flight task will bring about.
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), "timed out")
    }

    // MARK: Checking in

    @Test func breakShowsEveryoneThenSubmitLogsThem() async {
        let session = await runningNet()
        session.presentAddCheckIn()
        type("k7abc", "K7DEF", in: session)
        #expect(session.checkIns.count == 1)            // nobody joins the net before Submit

        session.takeBreak()
        #expect(session.checkInPage == .summary)
        #expect(session.batch.entered.count == 2)
        #expect(session.checkIns.count == 1)

        await session.submitCheckIns()
        #expect(session.checkIns.map(\.name) == ["Nora Control", "Ann Baker", "Dee Fox"])
        #expect(session.checkIns.map(\.callSign) == ["W7SKW", "K7ABC", "K7DEF"])
        #expect(session.log.last == "--- BREAK ---")
        #expect(session.checkInPage == .entry)          // an empty spreadsheet, for the next round
        #expect(session.batch.entered.isEmpty)
        #expect(stored("K7DEF", in: session)?.lastName == "Fox")

        session.takeBreak()                             // nobody new: back to the main screen
        #expect(session.checkInPage == nil)
        #expect(session.log.filter { $0 == "--- BREAK ---" }.count == 1)
    }

    @Test func submitAndCloseReturnsToTheMainScreen() async {
        let session = await runningNet()
        session.presentAddCheckIn()
        type("K7ABC", in: session)
        session.takeBreak()
        await session.submitCheckIns(thenClose: true)
        #expect(session.checkInPage == nil)
        #expect(session.checkIns.count == 2)
        session.presentAddCheckIn()
        #expect(session.batch.entered.isEmpty)
    }

    @Test func breakWithNobodyWaitingIsJustLogged() async {
        let session = await runningNet()
        session.presentAddCheckIn()
        session.takeBreak()
        #expect(session.checkInPage == nil)
        #expect(session.log.last == "--- BREAK ---")
    }

    /// Correcting a call sign on the summary refills its row.
    @Test func callSignCanBeCorrectedOnTheSummary() async throws {
        let session = await runningNet()
        let id = try #require(type("K7ABC", in: session).first)
        await session.batch.finishLookups()
        session.takeBreak()
        session.batch.typeCallSign("K7DEF", of: id)
        await session.submitCheckIns()
        let last = try #require(session.checkIns.last)
        #expect(last.name == "Dee Fox")
        #expect(last.city == "Bend")
        #expect(stored("K7ABC", in: session) == nil)     // looked up, never submitted
    }

    @Test func detailsWithoutACallSignHoldUpTheBreak() async throws {
        let session = await runningNet()
        type("K7ABC", in: session)
        session.batch.type("Bob", in: .firstName, of: session.batch.rows[1].id)
        session.presentAddCheckIn()
        session.takeBreak()
        #expect(session.checkInPage == .entry)
        #expect(session.errorMessage?.contains("Row 2") == true)
    }

    @Test func closingTheWindowKeepsWhatWasTyped() async {
        let session = await runningNet()
        session.presentAddCheckIn()
        type("K7ABC", in: session)
        session.closeCheckIns()
        #expect(session.batch.waitingCount == 1)
        #expect(session.hasUnsavedNet)
        await session.submitCheckIns()
        #expect(session.checkIns.last?.callSign == "K7ABC")
    }

    @Test func reportWaitsForUnsubmittedCheckIns() async {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        type("K7ABC", in: session)
        session.presentCloseNet()
        #expect(!session.isClosingNet)
        #expect(session.checkInPage == .summary)
        await session.submitCheckIns(thenClose: true)
        session.presentCloseNet()
        #expect(session.isClosingNet)
        await session.closeNet(additionalTraffic: 0)
        #expect(session.lastResult?.totalCheckins == 2)
    }

    // MARK: Traffic

    /// The net report is one piece of traffic; anything else passed adds to it.
    @Test func additionalTrafficIsAddedToTheReportsOwn() async throws {
        for (additional, total) in [(0, 1), (2, 3)] {
            let session = await runningNet()
            session.receivingStation = "W1AW"
            session.presentCloseNet()
            await session.closeNet(additionalTraffic: additional)
            #expect(!session.isClosingNet)
            #expect(try #require(session.lastResult).nts.line2.hasSuffix("checkins 1 traffic \(total)"))
            #expect(session.reportRows().last?.trafficMessages == total)
        }
    }

    @Test func trafficPassedAfterClosingMakesTheNetUnsavedAgain() async {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        session.additionalTraffic += 2
        await session.closeNet(additionalTraffic: session.additionalTraffic)
        #expect(session.lastResult?.nts.line2.hasSuffix("traffic 3") == true)
        #expect(!session.hasUnsavedNet)
        session.additionalTraffic += 1
        #expect(session.hasUnsavedNet)
        session.resetNet()
        #expect(session.additionalTraffic == 0)
    }

    @Test func closingNeedsAReceivingStation() async {
        let session = await runningNet()
        session.presentCloseNet()
        #expect(!session.isClosingNet)
        #expect(session.errorMessage?.contains("receiving") == true)
    }

    @Test func tickedRowsCarryThrough() async throws {
        let session = await runningNet()
        let ids = type("K7ABC", "K7DEF", in: session)
        session.batch.setReceivingStation(true, of: ids[0])
        session.batch.setReceivingStation(true, of: ids[1])     // only one can be
        session.batch.setAnnouncement(true, of: ids[0])
        session.batch.type("Deedee", in: .nickname, of: ids[1])
        session.takeBreak()
        await session.submitCheckIns()
        #expect(session.receivingStation == "K7DEF")
        #expect(session.receivingNickname == "Deedee")
        #expect(session.announcements.map(\.callSign) == ["K7ABC"])
        #expect(stored("K7DEF", in: session)?.nickname == "Deedee")
    }

    @Test func aRepeatedCallSignIsSubmittedOnce() async {
        let session = await runningNet()
        await checkIn("K7ABC", "k7abc", to: session)
        #expect(session.checkIns.map(\.callSign) == ["W7SKW", "K7ABC"])
    }

    /// Notes are kept with the operator and come back next time.
    @Test func notesAndNicknameComeBackFromTheDirectory() async throws {
        let session = await runningNet()
        let id = try #require(type("K7ABC", in: session).first)
        session.batch.type("Annie", in: .nickname, of: id)
        session.batch.type("Liaison", in: .notes, of: id)
        session.takeBreak()
        await session.submitCheckIns()

        session.resetNet()
        type("K7ABC", in: session)
        let row = session.batch.rows[0]
        #expect(row.lookup == .local)
        #expect([row.firstName, row.nickname, row.lastName, row.city, row.notes]
                == ["Ann", "Annie", "Baker", "Portland", "Liaison"])
    }

    @Test func unknownStationIsNotStored() async {
        let session = await runningNet()
        await checkIn("K7ZZZ", to: session)
        #expect(session.checkIns.last?.callSign == "K7ZZZ")
        #expect(stored("K7ZZZ", in: session) == nil)
    }

    // MARK: Changing a logged check-in

    @Test func editingShowsTheSameDetailsAndSavesThem() async throws {
        let session = await runningNet()
        await checkIn("K7ABC", to: session)
        let logged = try #require(session.checkIns.last)
        session.presentEditCheckIn(id: logged.id)
        let edit = try #require(session.edit)
        #expect(edit.rows.count == 1)
        #expect(edit.rows[0].lastName == "Baker")
        edit.type("", in: .city, of: edit.rows[0].id)            // clearing a cell is an edit
        edit.type("Moved", in: .notes, of: edit.rows[0].id)
        await session.saveEdit()
        #expect(session.edit == nil)
        #expect(session.checkIns.count == 2)
        #expect(session.checkIns.last?.id == logged.id)
        #expect(session.checkIns.last?.city == "")
        #expect(stored("K7ABC", in: session)?.notes == "Moved")
    }

    /// Correcting a logged call sign brings in the right operator, but keeps
    /// what is there when nothing is known about the new one.
    @Test func correctingALoggedCallSign() async throws {
        let session = await runningNet()
        let id = try #require(type("K7ABC", in: session).first)
        session.batch.type("Annie", in: .nickname, of: id)
        session.takeBreak()
        await session.submitCheckIns()
        let logged = try #require(session.checkIns.last)

        func correct(to call: String) async throws {
            session.presentEditCheckIn(id: logged.id)
            let edit = try #require(session.edit)
            for end in 1...call.count { edit.typeCallSign(String(call.prefix(end)), of: edit.rows[0].id) }
            await session.saveEdit()
        }
        try await correct(to: "K7ZZZ")
        #expect(session.checkIns.last?.callSign == "K7ZZZ")
        #expect(session.checkIns.last?.name == "Ann Baker")
        try await correct(to: "K7DEF")
        #expect(session.checkIns.last?.name == "Dee Fox")
        #expect(session.checkIns.last?.nickname == "")
        #expect(stored("K7DEF", in: session)?.nickname == "")
    }

    @Test func untickingTheReceivingStationUnsetsIt() async throws {
        let session = await runningNet()
        let id = try #require(type("K7ABC", in: session).first)
        session.batch.setReceivingStation(true, of: id)
        session.takeBreak()
        await session.submitCheckIns()
        session.presentEditCheckIn(id: try #require(session.checkIns.last).id)
        let edit = try #require(session.edit)
        #expect(edit.rows[0].isReceivingStation)
        edit.setReceivingStation(false, of: edit.rows[0].id)
        await session.saveEdit()
        #expect(session.receivingStation.isEmpty)
    }

    // MARK: Reports

    @Test func lateCheckInMakesTheNetUnsavedAgain() async {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.generateReport()
        #expect(!session.hasUnsavedNet)
        await checkIn("K7ABC", to: session)
        #expect(session.hasUnsavedNet)
        await session.closeNet(additionalTraffic: 0)
        #expect(!session.hasUnsavedNet)
        #expect(session.reportCount == 1)               // the same message, updated
        #expect(session.reportRows().first?.checkins == 2)
    }

    @Test func generatingTwiceLogsOneMessage() async {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.generateReport()
        await session.generateReport()
        #expect(session.reportCount == 1)
        #expect(session.errorMessage?.contains("Nothing has changed") == true)
    }

    /// The report holds what was on screen when Generate was clicked, so an
    /// edit made during its QRZ lookup is still unsaved afterwards.
    @Test func editDuringReportLookupStaysUnsaved() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        FakeQRZ.holdLookups()
        let report = Task { await session.generateReport() }
        try await until { FakeQRZ.waitingCount == 1 }
        session.receivingStation = "K7DEF"
        FakeQRZ.releaseLookups()
        await report.value
        #expect(session.lastResult?.nts.toStation == "W1AW")
        #expect(session.hasUnsavedNet)
    }

    @Test func reportCanBeRemadeOnceItsFilesAreGone() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.generateReport()
        try FileManager.default.removeItem(at: #require(session.lastResult).checkinListURL)
        await session.generateReport()
        #expect(session.reportCount == 1)
        #expect(FileManager.default.fileExists(atPath: try #require(session.lastResult).checkinListURL.path))
    }

    @Test func reportCanBeRemadeInANewlyChosenFolder() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.generateReport()
        let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: true)
        session.setCheckinListDirectory(elsewhere)
        await session.generateReport()
        #expect(session.reportCount == 1)
        #expect(session.lastResult?.checkinListURL.deletingLastPathComponent().lastPathComponent == "elsewhere")
    }

    /// Closing again after a correction: one report, its number kept.
    @Test func closingAgainCanKeepTheMessageNumber() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        let first = try #require(session.lastResult)
        #expect(session.replaceableReport?.messageNumber == first.messageNumber)

        await checkIn("K7ABC", to: session)
        await session.closeNet(additionalTraffic: 2, numbering: .keep)
        let second = try #require(session.lastResult)
        #expect(second.messageNumber == first.messageNumber)
        #expect(second.nts.messageNumber == first.nts.messageNumber)
        let rows = session.reportRows()
        #expect(rows.count == 1)
        #expect(rows[0].checkins == 2 && rows[0].trafficMessages == 3)
        #expect(rows[0].pdfFile == second.netReportURL.path)
        #expect(session.nextMessageNumber == first.messageNumber + 1)
    }

    /// The PDFs a correction replaces are kept beside the new ones, unchanged.
    @Test func correctedReportKeepsTheOriginalsAsBackups() async throws {
        let files = FileManager.default
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        let first = try #require(session.lastResult)
        let original = try Data(contentsOf: first.netReportURL)

        for traffic in 1...2 { await session.closeNet(additionalTraffic: traffic, numbering: .keep) }
        let last = try #require(session.lastResult)
        #expect(files.fileExists(atPath: last.netReportURL.path))
        let stem = first.netReportURL.deletingPathExtension().lastPathComponent
        let folder = first.netReportURL.deletingLastPathComponent()
        #expect(try Data(contentsOf: folder.appendingPathComponent("\(stem)_backup.pdf")) == original)
        for kind in [folder, first.checkinListURL.deletingLastPathComponent()] {
            let names = try files.contentsOfDirectory(atPath: kind.path)
            #expect(names.count == 3)                                       // the report and two backups
            #expect(names.filter { $0.contains("_backup") }.count == 2)
        }
        #expect(session.log.contains { $0.contains("Original kept as \(stem)_backup.pdf") })
    }

    @Test func aNewMessageLeavesTheFirstReportAlone() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        let first = try #require(session.lastResult)
        await session.closeNet(additionalTraffic: 1, numbering: .new)
        #expect(FileManager.default.fileExists(atPath: first.netReportURL.path))
        #expect(session.lastResult?.backups.isEmpty == true)
    }

    @Test func closingAgainCanUseANewNumber() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        await session.closeNet(additionalTraffic: 0, numbering: .new)    // asked for, so even unchanged
        #expect(session.reportRows().map(\.messageNumber) == [1, 2])
    }

    /// The same number in another data folder is somebody else's report.
    @Test func numberIsNotKeptAcrossDataFolders() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        let elsewhere = folder.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try NetDatabase(path: elsewhere.appendingPathComponent("netreport.sqlite").path)
            .appendReport(messageNumber: 1, userCallSign: "K7DEF", receivingStation: "W1AW",
                          checkins: 9, trafficMessages: 1, pdfPath: "/elsewhere.pdf")
        session.useDatabase(at: elsewhere)
        #expect(session.replaceableReport == nil)
        await session.closeNet(additionalTraffic: 1)
        #expect(session.reportRows().map(\.messageNumber) == [1, 2])
        #expect(session.reportRows().first?.checkins == 9)
    }

    @Test func deletingTheLastReportAllowsMakingItAgain() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.generateReport()
        session.deleteReport(id: try #require(session.reportRows().first).id)
        await session.generateReport()
        #expect(session.reportCount == 1)
    }

    // MARK: Doing something else while a lookup is in flight

    @Test func startingTwiceStartsOneNet() async throws {
        let session = await signedIn()
        session.operatorCallSign = "W7SKW"
        FakeQRZ.holdLookups()
        let first = Task { await session.startNet() }
        try await until { FakeQRZ.waitingCount == 1 }
        let second = Task { await session.startNet() }
        try await Task.sleep(for: .milliseconds(50))   // time for a second lookup, if it makes one
        FakeQRZ.releaseLookups()
        await first.value
        await second.value
        #expect(FakeQRZ.lookups == ["W7SKW"])
        #expect(session.log.filter { $0.hasPrefix("Net started") }.count == 1)
    }

    @Test func newNetDropsAReportStillInFlight() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        FakeQRZ.holdLookups()
        let report = Task { await session.generateReport() }
        try await until { FakeQRZ.waitingCount == 1 }
        session.resetNet()
        FakeQRZ.releaseLookups()
        await report.value
        #expect(session.reportCount == 0)
        #expect(session.lastResult?.messageNumber == nil)
    }

    @Test func newNetDropsACheckInStillInFlight() async throws {
        let session = await runningNet()
        FakeQRZ.holdLookups()
        type("K7ABC", in: session)
        session.takeBreak()
        let submit = Task { await session.submitCheckIns() }
        try await until { FakeQRZ.waitingCount == 1 }
        session.resetNet()
        FakeQRZ.releaseLookups()
        await submit.value
        #expect(session.checkIns.isEmpty)
        #expect(session.log.isEmpty)
    }

    // MARK: Quitting

    /// PDFs in the data folder, reports and backups alike.
    private var savedPDFs: [String] {
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        return (all?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "pdf" }.map(\.lastPathComponent)
    }

    private func countingQuits(_ session: NetSession) -> () -> Int {
        let quits = Counter()
        session.quit = { quits.count += 1 }
        return { quits.count }
    }
    private final class Counter { var count = 0 }

    @Test func closingFirstSavesTheReportsThenQuits() async {
        let session = await runningNet()
        let quits = countingQuits(session)
        session.receivingStation = "W1AW"
        session.presentAddCheckIn()                     // open but empty: must not hide the question
        let number = session.nextMessageNumber
        #expect(session.hasUnsavedNet)
        #expect(session.closeQuestion(before: .quit).details.contains("message #\(number)"))
        session.closeNet(then: .quit)
        #expect(session.isClosingNet && session.afterClosing == .quit && session.checkInPage == nil)
        #expect(quits() == 0)                           // not before the reports are saved
        await session.closeNet(additionalTraffic: 2)
        #expect(quits() == 1)
        #expect(!session.hasUnsavedNet)
        #expect(session.nextMessageNumber == number + 1)
        #expect(session.reportRows().map(\.trafficMessages) == [3])
        #expect(savedPDFs.count == 2)
    }

    /// Asking is all that has happened when Quit Without Saving is chosen.
    @Test func quittingWithoutSavingLeavesNothingBehind() async {
        let session = await runningNet()
        await checkIn("K7ABC", to: session)
        type("K7DEF", in: session)
        #expect(session.hasUnsavedNet)
        let question = session.closeQuestion(before: .quit)
        #expect(question.details.contains("2 check-ins and 1 more not yet submitted"))
        #expect(question.details.contains("#1 stays the next message number"))
        #expect(savedPDFs.isEmpty)
        let reopened = launched()
        reopened.useDatabase(at: folder)
        #expect(reopened.nextMessageNumber == 1)
        #expect(reopened.reportCount == 0)
    }

    @Test func aClosedNetIsNotAskedAboutUntilItChanges() async {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        #expect(!session.hasUnsavedNet)
        await checkIn("K7ABC", to: session)
        #expect(session.hasUnsavedNet)
        #expect(session.closeQuestion(before: .quit).details.contains("changed since message #1"))
        #expect(session.closeQuestion(before: .quit).details.contains("keep #1 or use #2"))
    }

    /// Closing for its own sake afterwards must not quit the app.
    @Test func quittingIsCalledOffWhenTheNetCannotBeClosedYet() async {
        let session = await runningNet()
        let quits = countingQuits(session)
        session.closeNet(then: .quit)                      // no receiving station
        #expect(!session.isClosingNet && session.afterClosing == nil)
        #expect(session.errorMessage?.contains("receiving") == true)
        session.receivingStation = "W1AW"

        type("K7ABC", in: session)
        session.closeNet(then: .quit)                      // someone not yet submitted
        #expect(session.checkInPage == .summary && session.afterClosing == nil)
        await session.submitCheckIns(thenClose: true)

        session.presentEditCheckIn(id: session.checkIns[1].id)
        session.closeNet(then: .quit)                      // a check-in half changed
        #expect(session.edit != nil && !session.isClosingNet && session.afterClosing == nil)
        session.cancelEdit()

        session.closeNet(then: .quit)
        session.cancelClosing()                         // thought better of it
        session.presentCloseNet()
        await session.closeNet(additionalTraffic: 0)
        #expect(session.reportCount == 1)
        #expect(quits() == 0)
    }

    @Test func aFailedSaveDoesNotQuit() async {
        let session = await runningNet()
        let quits = countingQuits(session)
        session.receivingStation = "W1AW"
        session.setNetReportsDirectory(URL(fileURLWithPath: "/dev/null/reports"))
        session.closeNet(then: .quit)
        await session.closeNet(additionalTraffic: 0)
        #expect(quits() == 0)
        #expect(session.errorMessage?.contains("Failed") == true)
        #expect(session.hasUnsavedNet && session.afterClosing == nil)
        #expect(session.nextMessageNumber == 1)
    }

    /// Quitting while Close Net is still waiting on QRZ waits for that report
    /// rather than making a second one.
    @Test func quittingWhileTheNetIsClosingWaitsForIt() async throws {
        let session = await runningNet()
        let quits = countingQuits(session)
        session.receivingStation = "W1AW"
        FakeQRZ.holdLookups()
        let closing = Task { await session.closeNet(additionalTraffic: 0) }
        try await until { FakeQRZ.waitingCount == 1 }
        session.closeNet(then: .quit)
        #expect(!session.isClosingNet && quits() == 0)
        FakeQRZ.releaseLookups()
        await closing.value
        #expect(quits() == 1)
        #expect(session.reportCount == 1)
    }

    /// Only a net that would be lost is worth a question.
    @Test func quittingWithNothingToSaveIsImmediate() async {
        let session = await runningNet()
        AppDelegate.session = session
        defer { AppDelegate.session = nil }
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        let app = AppDelegate()
        #expect(app.applicationShouldTerminate(.shared) == .terminateNow)
        session.resetNet()
        #expect(app.applicationShouldTerminate(.shared) == .terminateNow)
    }

    @Test func aHalfChangedCheckInCountsAsUnsaved() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        session.presentEditCheckIn(id: session.checkIns[0].id)
        #expect(!session.hasUnsavedNet)                 // only looked at
        let edit = try #require(session.edit)
        edit.type("Mobile", in: .notes, of: edit.rows[0].id)
        #expect(session.hasUnsavedNet)
        session.cancelEdit()
        #expect(!session.hasUnsavedNet)
    }

    /// The second click finds the report being made, and must not undo what is
    /// to follow it.
    @Test func aDoubleClickStillQuits() async throws {
        let session = await runningNet()
        let quits = countingQuits(session)
        session.receivingStation = "W1AW"
        session.closeNet(then: .quit)
        FakeQRZ.holdLookups()
        let first = Task { await session.closeNet(additionalTraffic: 0) }
        try await until { FakeQRZ.waitingCount == 1 }
        await session.closeNet(additionalTraffic: 0)
        #expect(session.afterClosing == .quit)
        FakeQRZ.releaseLookups()
        await first.value
        #expect(quits() == 1 && session.reportCount == 1)
    }

    /// On a row with no call sign yet, there is still something to lose.
    @Test func detailsWithoutACallSignCountAsUnsaved() async {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        #expect(!session.hasUnsavedNet)
        session.batch.type("Pat", in: .firstName, of: session.batch.rows[0].id)
        #expect(session.hasUnsavedNet)
        #expect(session.closeQuestion(before: .quit).details.contains("1 more not yet submitted"))
    }

    // MARK: New Net

    /// Answers the question, counting how often it was asked.
    private final class Asked {
        var questions: [NetSession.CloseQuestion] = []
        let answer: NetSession.CloseAnswer
        init(_ answer: NetSession.CloseAnswer) { self.answer = answer }
        func callAsFunction(_ question: NetSession.CloseQuestion) -> NetSession.CloseAnswer {
            questions.append(question)
            return answer
        }
    }

    @Test func newNetCanCloseTheOldOneFirst() async {
        let session = await runningNet()
        let quits = countingQuits(session), asked = Asked(.closeFirst)
        session.startNewNet { asked($0) }               // no receiving station yet
        #expect(session.netStarted && !session.isClosingNet && session.afterClosing == nil)
        session.receivingStation = "W1AW"
        session.startNewNet { asked($0) }
        #expect(asked.questions.last?.title == "Close the net before starting a new net?")
        #expect(asked.questions.last?.discard == "Start Without Saving")
        #expect(session.isClosingNet && session.afterClosing == .newNet && session.netStarted)
        await session.closeNet(additionalTraffic: 1)
        #expect(!session.netStarted && session.checkIns.isEmpty && session.afterClosing == nil)
        #expect(session.reportRows().map(\.trafficMessages) == [2])
        #expect(session.nextMessageNumber == 2)
        #expect(savedPDFs.count == 2)
        #expect(quits() == 0)
    }

    @Test func newNetWithoutSavingOrCancelled() async {
        let session = await runningNet()
        let cancel = Asked(.cancel), discard = Asked(.discard)
        session.startNewNet { cancel($0) }
        #expect(session.netStarted && session.checkIns.count == 1)
        session.startNewNet { discard($0) }
        #expect(!session.netStarted && session.checkIns.isEmpty)
        #expect(savedPDFs.isEmpty && session.nextMessageNumber == 1)
    }

    @Test func newNetAfterClosingDoesNotAsk() async {
        let session = await runningNet()
        let asked = Asked(.cancel)
        session.receivingStation = "W1AW"
        await session.closeNet(additionalTraffic: 0)
        session.startNewNet { asked($0) }
        #expect(asked.questions.isEmpty && !session.netStarted)
    }

    /// SwiftUI installs its own delegate after ours, which left the red button
    /// only hiding the window.
    @Test func theCloseButtonStaysOursWhenSwiftUITakesTheWindowBack() {
        final class Theirs: NSObject, NSWindowDelegate {}
        let theirs = Theirs()
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Color.clear.background(WindowCloseInterceptor()))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.delegate is CloseProxy)
        window.delegate = theirs
        window.update()
        let proxy = window.delegate as? CloseProxy
        #expect(proxy?.forwardee === theirs)

        // Nor may a sheet, such as the check-in window, turn off quitting.
        let sheet = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 50),
                             styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderBack(nil)                           // a sheet needs a window that is up
        window.beginSheet(sheet) { _ in }
        #expect(window.attachedSheet === sheet)
        window.update()
        #expect(!sheet.preventsApplicationTerminationWhenModal)
        // Whichever window it is on: Add Operators is on the Databases window.
        let other = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100),
                             styleMask: [.titled], backing: .buffered, defer: true)
        let its = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 50),
                           styleMask: [.titled], backing: .buffered, defer: true)
        for each in [other, its] { each.isReleasedWhenClosed = false }
        other.alphaValue = 0
        other.orderBack(nil)
        other.beginSheet(its) { _ in }
        other.update()
        #expect(!its.preventsApplicationTerminationWhenModal)
        other.endSheet(its)
        other.close()
        window.endSheet(sheet)
        window.close()
    }

    // MARK: Choosing a database

    @Test func nothingIsOpenedUntilADatabaseIsChosen() throws {
        let other = try makeFolder("other", with: "K7DEF")
        let session = launched()
        #expect(session.needsDatabaseChoice)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("users.sqlite").path))
        #expect(session.operatorCount == 0)

        #expect(session.pickDatabase(at: other) { _ in false })      // has databases: nothing to ask
        #expect(!session.needsDatabaseChoice)
        #expect(session.operatorRows().map(\.callSign) == ["K7DEF"])
        #expect(session.outputDirectory.path == other.path)
    }

    @Test func theLastDatabaseIsOfferedNextTimeAndEarlierOnesToo() throws {
        let first = try makeFolder("first", with: "K7ABC"), second = try makeFolder("second", with: "K7DEF")
        let session = launched()
        session.pickDatabase(at: first)
        session.pickDatabase(at: second)

        let next = launched()
        #expect(next.needsDatabaseChoice)
        #expect(next.outputDirectory.path == second.path)
        #expect(next.recentFolders.map(\.lastPathComponent).prefix(2) == ["second", "first"])
    }

    /// A wrong folder must not quietly become a new, empty database.
    @Test func aFolderWithoutADatabaseIsAskedAbout() throws {
        let wrong = folder.appendingPathComponent("holiday photos", isDirectory: true)
        try FileManager.default.createDirectory(at: wrong, withIntermediateDirectories: true)
        let session = signedOut()
        var asked: [NetSession.DatabaseOffer] = []
        #expect(!session.pickDatabase(at: wrong) { asked.append($0); return false })
        #expect(asked == [.startEmpty(wrong)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: wrong.path).isEmpty)
        #expect(session.outputDirectory.path == folder.path)

        #expect(session.pickDatabase(at: wrong) { _ in true })
        #expect(session.outputDirectory.path == wrong.path)
        #expect(session.needsDatabaseSetup)
    }

    @Test func anUnpluggedDriveIsReportedAndNothingIsCreated() {
        let session = launched()
        let gone = folder.appendingPathComponent("unplugged", isDirectory: true)
        #expect(!session.pickDatabase(at: gone) { _ in true })
        #expect(session.errorMessage?.contains("isn't there") == true)
        #expect(session.needsDatabaseChoice)
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }

    @Test func aDatabaseThatWontOpenLeavesTheCurrentOneInUse() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker"))
        let bad = folder.appendingPathComponent("bad", isDirectory: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("not a database at all, just some text".utf8).write(to: bad.appendingPathComponent("users.sqlite"))
        #expect(!session.pickDatabase(at: bad))
        #expect(session.errorMessage != nil)
        #expect(session.outputDirectory.path == folder.path)
        #expect(session.operatorRows().map(\.callSign) == ["K7ABC"])
    }

    /// The point of it: what Back Up… saved to a drive can be used from there.
    @Test func backupCopiesCanBeUsedWhereTheyAre() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", notes: "Liaison"))
        let drive = folder.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let backup = drive.appendingPathComponent("netreport-users-20261228_200000.sqlite")
        try session.userDatabase.backup(to: backup)
        let before = try Data(contentsOf: backup)

        var asked: NetSession.DatabaseOffer?
        #expect(session.pickDatabase(at: drive) { asked = $0; return true })
        guard case .useBackups(let backups, _) = asked else { Issue.record("not offered"); return }
        #expect(backups.operators?.lastPathComponent == backup.lastPathComponent)
        #expect(backups.reports == nil)
        #expect(session.operatorRows().first?.notes == "Liaison")
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox"))
        #expect(try Data(contentsOf: backup) == before)              // the backup itself is not used up
    }

    // MARK: Editing the directory outside a net

    @Test func editingACellSavesJustThatCell() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", city: "Portland", state: "OR"))
        session.holdOperatorEdit("Mobile on Sun", in: .init(call: "K7ABC", field: .notes))
        session.holdOperatorEdit("Mobile on Sundays", in: .init(call: "K7ABC", field: .notes))
        #expect(stored("K7ABC", in: session)?.notes == "")            // still being typed
        // Something else changes the same operator meanwhile.
        session.additions.typeCallSign("K7ABC", of: session.additions.rows[0].id)
        session.additions.type("Salem", in: .city, of: session.additions.rows[0].id)
        session.writeAdditions()
        session.commitOperatorEdits()
        let saved = try #require(stored("K7ABC", in: session))
        #expect(saved.notes == "Mobile on Sundays")
        #expect(saved.city == "Salem")

        // Moving to another cell saves the one before it.
        session.holdOperatorEdit("Anne", in: .init(call: "K7ABC", field: .firstName))
        session.holdOperatorEdit("", in: .init(call: "K7ABC", field: .state))
        #expect(stored("K7ABC", in: session)?.name == "Anne Baker")
        session.commitOperatorEdits()
        #expect(stored("K7ABC", in: session)?.state == "")
        #expect(session.checkIns.isEmpty)
    }

    @Test func aHeldEditGoesToTheDatabaseItWasTypedIn() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox"))
        session.holdOperatorEdit("Typed here", in: .init(call: "K7DEF", field: .notes))
        session.pickDatabase(at: try makeFolder("other", with: "K7DEF"))
        session.commitOperatorEdits()
        #expect(stored("K7DEF", in: session)?.notes == "")
        session.pickDatabase(at: folder)
        #expect(stored("K7DEF", in: session)?.notes == "Typed here")
    }

    @Test func operatorsCanBeAddedWithoutANet() async throws {
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", nickname: "Annie", city: "Portland"))
        let rows = session.additions.rows
        session.additions.typeCallSign("K7DEF", of: rows[0].id)        // from QRZ
        session.additions.typeCallSign("k7abc", of: rows[1].id)        // already known: a note is added
        session.additions.type("Heard on 2m", in: .notes, of: rows[1].id)
        session.additions.typeCallSign("K7ZZZ", of: rows[2].id)        // unknown, but asked for by name
        #expect(await session.saveAdditions() == nil)

        #expect(stored("K7DEF", in: session)?.name == "Dee Fox")
        #expect(stored("K7ABC", in: session)?.nickname == "Annie")
        #expect(stored("K7ABC", in: session)?.notes == "Heard on 2m")
        #expect(stored("K7ZZZ", in: session) != nil)
        #expect(session.additions.entered.isEmpty)
        #expect(!session.netStarted && session.checkIns.isEmpty)
        #expect(session.log.allSatisfy { !$0.contains("BREAK") })
    }

    /// A round is saved in one go; the directory and its count must come out as
    /// if each had been saved alone.
    @Test func aRoundSavedTogetherIsAllThere() async throws {
        let session = await runningNet()
        let before = session.operatorCount
        await checkIn("K7ABC", "K7DEF", "k7abc", to: session)
        #expect(session.operatorCount == before + 2)
        let reopened = launched()
        reopened.useDatabase(at: folder)
        #expect(reopened.operatorRows().map(\.callSign) == ["K7ABC", "K7DEF", "W7SKW"])
        #expect(stored("K7ABC", in: reopened)?.lastName == "Baker")
    }

    /// As when a backup drive is unplugged: what was typed must survive.
    @Test func whatCannotBeSavedIsNotLost() async throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox"))
        session.additions.typeCallSign("K7NEW", of: session.additions.rows[0].id)
        session.additions.type("Heard on 2m", in: .notes, of: session.additions.rows[0].id)
        let users = folder.appendingPathComponent("users.sqlite"), away = folder.appendingPathComponent("away")
        try FileManager.default.moveItem(at: users, to: away)

        #expect(await session.saveAdditions()?.contains("Could not save") == true)
        #expect(session.errorMessage == nil)                    // said beside the grid
        #expect(session.additions.rows[0].notes == "Heard on 2m")
        #expect(!session.writeAdditions())
        #expect(session.additions.waitingCount == 1)

        let city = NetSession.DirectoryCell(call: "K7DEF", field: .city)
        session.holdOperatorEdit("Bend", in: city)
        #expect(session.commitOperatorEdits()?.contains("K7DEF") == true)
        // Failing in the editor as well leaves all of that as it is.
        let entry = UserEntry(callSign: "K7DEF", name: "Dee Fox")
        #expect(!session.saveOperator(NetSession.OperatorDraft(original: entry, entry: entry)))
        session.errorMessage = nil
        #expect(session.operatorEditProblem?.contains("city") == true)
        #expect(session.heldText(in: city) == "Bend")
        #expect(!session.backupDatabase(.operators))            // it would be missing from it

        // The drive is back, and the same database is opened again.
        try FileManager.default.moveItem(at: away, to: users)
        session.holdOperatorEdit("Liaison", in: .init(call: "K7DEF", field: .notes))
        session.useDatabase(at: folder)
        #expect(session.operatorEditProblem == nil && session.heldText(in: city) == nil)
        #expect(stored("K7DEF", in: session)?.city == "Bend")
        #expect(stored("K7DEF", in: session)?.notes == "Liaison")
        #expect(await session.saveAdditions() == nil)
        #expect(stored("K7NEW", in: session)?.notes == "Heard on 2m")
    }

    /// It was typed about somebody in the other one.
    @Test func whatCannotBeSavedDoesNotGoIntoAnotherDatabase() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox"))
        let other = try makeFolder("other", with: "K7DEF")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("users.sqlite"))
        session.holdOperatorEdit("Typed here", in: .init(call: "K7DEF", field: .notes))
        session.useDatabase(at: other)
        #expect(session.errorMessage?.contains("K7DEF") == true)
        #expect(session.operatorEditProblem == nil)
        #expect(session.commitOperatorEdits() == nil && stored("K7DEF", in: session)?.notes == "")
    }

    @Test func quittingAsksAboutOperatorsBeingAdded() async throws {
        let session = await runningNet()
        var asked: [Int] = []
        func answer(_ answer: NetSession.LeavingAnswer) -> Bool { session.mayGiveUpAdditions { asked.append($0); return answer } }
        #expect(answer(.cancel) && asked.isEmpty)               // nothing to ask about

        session.additions.typeCallSign("K7ABC", of: session.additions.rows[0].id)
        session.additions.type("Pat", in: .firstName, of: session.additions.rows[1].id)
        #expect(!answer(.cancel))
        // Discarding goes with quitting, which may be called off yet.
        #expect(answer(.discard))
        #expect(session.additions.enteredCount == 2)
        // One of them can't be saved, so none is dropped.
        #expect(!answer(.save))
        #expect(session.errorMessage?.contains("Row 2") == true)
        #expect(session.additions.enteredCount == 2)
        #expect(asked == [2, 2, 2])

        session.additions.typeCallSign("K7DEF", of: session.additions.rows[1].id)
        #expect(answer(.save))
        #expect(session.additions.enteredCount == 0)
        #expect(stored("K7DEF", in: session)?.firstName == "Pat")
    }

    /// A grid can be put away for a while, and the directory change meanwhile.
    @Test func savingARowLeavesNewerDetailsAlone() async throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", city: "Bend", notes: "Old note"))
        let id = session.additions.rows[0].id
        session.additions.typeCallSign("K7ABC", of: id)
        session.additions.type("Bend", in: .city, of: id)       // reported on being left, not typed
        session.additions.type("Annie", in: .nickname, of: id)
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", street: "1 New Rd", city: "Salem", notes: "New note"))
        session.writeAdditions()
        let saved = try #require(stored("K7ABC", in: session))
        #expect([saved.name, saved.nickname, saved.street, saved.city, saved.notes] == ["Ann Baker", "Annie", "1 New Rd", "Salem", "New note"])

        // And it is up to date when shown again.
        session.additions.typeCallSign("K7ABC", of: session.additions.rows[0].id)
        session.holdOperatorEdit("Newer still", in: .init(call: "K7ABC", field: .notes))
        session.commitOperatorEdits()
        session.additions.refillFromDirectory()
        #expect(session.additions.rows[0].notes == "Newer still")
    }

    /// Details typed before the call sign, or before it was corrected, may be
    /// replaced by a lookup; those that weren't are on show, so are saved.
    @Test func detailsTypedBeforeTheCallSignAreSaved() async throws {
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", notes: "Liaison"))
        let id = session.additions.rows[0].id
        session.additions.type("Bend", in: .city, of: id)
        session.additions.type("Bob", in: .firstName, of: id)
        session.additions.typeCallSign("K7ABC", of: id)
        #expect(session.additions.rows[0].city == "Bend" && session.additions.rows[0].firstName == "Ann")
        session.writeAdditions()
        #expect(stored("K7ABC", in: session)?.city == "Bend")
        #expect(stored("K7ABC", in: session)?.name == "Ann Baker")

        // Typed, then looked up again without an answer.
        session.saveOperator(UserEntry(callSign: "K7ZZZ", name: "Zed Young", city: "Salem"))
        let next = session.additions.rows[0].id
        session.additions.typeCallSign("K7ZZZ", of: next)
        session.additions.type("Eugene", in: .city, of: next)
        session.additions.refreshFromQRZ(next)
        await session.additions.pendingLookups()
        session.writeAdditions()
        #expect(stored("K7ZZZ", in: session)?.city == "Eugene")
    }

    @Test func aNameFromQRZIsNotMixedWithTheOldOne() async throws {
        FakeQRZ.reset(["K7CLB": .init(last: "Salem Radio Club", city: "Salem", state: "OR")])
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7CLB", name: "Bob Smith", county: "Marion"))
        let id = session.additions.rows[0].id
        session.additions.typeCallSign("K7CLB", of: id)
        session.additions.refreshFromQRZ(id)
        await session.additions.pendingLookups()
        session.writeAdditions()
        let saved = try #require(stored("K7CLB", in: session))
        #expect([saved.name, saved.firstName, saved.lastName, saved.county] == ["Salem Radio Club", "", "Salem Radio Club", "Marion"])
    }

    /// Asking QRZ again replaces what was typed only with what QRZ has.
    @Test func aCorrectionQRZHasNothingForIsKept() async throws {
        FakeQRZ.reset(["K7ABC": .init(first: "Ann", last: "Baker", city: "Salem", state: "OR")])     // no county
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", city: "Bend", county: "Marion"))
        let grid = session.additions, id = grid.rows[0].id
        grid.typeCallSign("K7ABC", of: id)
        grid.type("Deschutes", in: .county, of: id)
        grid.type("Sisters", in: .city, of: id)
        grid.refreshFromQRZ(id)
        await grid.pendingLookups()
        #expect(grid.rows[0].county == "Deschutes" && grid.rows[0].city == "Salem")
        session.writeAdditions()
        #expect(stored("K7ABC", in: session)?.county == "Deschutes" && stored("K7ABC", in: session)?.city == "Salem")
    }

    /// Whatever QRZ has nothing for is left exactly as it was: typed, cleared,
    /// or copied from the directory.
    @Test func askingQRZAgainLeavesTheRestAlone() async throws {
        FakeQRZ.reset(["K7CLB": .init(city: "Salem", state: "OR")])         // no name
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7CLB", name: "Ann Baker", firstName: "Ann", lastName: "Baker", county: "Marion"))
        let grid = session.additions, id = grid.rows[0].id
        grid.typeCallSign("K7CLB", of: id)
        grid.type("", in: .firstName, of: id)
        grid.type("Salem Radio Club", in: .lastName, of: id)
        grid.refreshFromQRZ(id)
        await grid.pendingLookups()
        #expect([grid.rows[0].firstName, grid.rows[0].lastName, grid.rows[0].city, grid.rows[0].county]
                == ["", "Salem Radio Club", "Salem", "Marion"])
        session.writeAdditions()
        #expect(stored("K7CLB", in: session)?.name == "Salem Radio Club")
    }

    @Test func aTypedNameIsNotJoinedToOneAddedLater() async throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "", city: "Bend"))
        let grid = session.additions, id = grid.rows[0].id
        grid.type("Bob", in: .firstName, of: id)
        grid.typeCallSign("K7ABC", of: id)
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", firstName: "Ann", lastName: "Baker", city: "Salem"))
        grid.refillFromDirectory()
        #expect([grid.rows[0].firstName, grid.rows[0].lastName, grid.rows[0].city] == ["Bob", "", "Salem"])
        session.writeAdditions()
        #expect(stored("K7ABC", in: session)?.name == "Bob")            // as shown
    }

    /// The spinner may turn for a while, with the net going on.
    @Test func typingWhileTheSpinnerTurnsWins() async throws {
        FakeQRZ.reset(["K7ABC": .init(first: "Carl", last: "Jones", city: "Salem", county: "Marion", state: "WA")])
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", firstName: "Ann", lastName: "Baker", state: "OR"))
        let grid = session.additions, id = grid.rows[0].id
        grid.typeCallSign("K7ABC", of: id)
        grid.type("Linn", in: .county, of: id)                  // before asking, so to be replaced
        FakeQRZ.holdLookups()
        grid.refreshFromQRZ(id)
        try await until { FakeQRZ.waitingCount == 1 }
        grid.type("Bend", in: .city, of: id)
        grid.type("Annie", in: .firstName, of: id)
        // Meanwhile the directory gains something QRZ knows nothing about.
        session.holdOperatorEdit("Liaison", in: .init(call: "K7ABC", field: .notes))
        FakeQRZ.releaseLookups()
        await grid.pendingLookups()
        let row = grid.rows[0]
        #expect([row.firstName, row.lastName, row.city, row.county, row.state, row.notes]
                == ["Annie", "Baker", "Bend", "Marion", "WA", "Liaison"])
    }

    /// The person it was about has changed, so none of the old details may stay.
    @Test func correctingALoggedCallSignTakesTheNewStationsDetails() async {
        let nell = HamRecord(callSign: "K7NEW", name: "Nell West", firstName: "Nell", lastName: "West",
                             street: "", city: "Bend", county: "Unknown", state: "OR")
        let checkIn = CheckIn(callSign: "K7OLD", firstName: "Olive", lastName: "Dale", city: "Salem", county: "Marion")
        let batch = CheckInBatch(directory: { _ in nil }, qrz: { _ in .found(nell) },
                                 editing: (checkIn.id, .init(editing: checkIn, isReceivingStation: false)))
        batch.typeCallSign("K7NEW", of: batch.rows[0].id)
        #expect(batch.rows[0].firstName == "Olive")             // it may only be a typing mistake
        await batch.finishLookups()
        #expect([batch.rows[0].firstName, batch.rows[0].city, batch.rows[0].county] == ["Nell", "Bend", ""])
    }

    /// Text a cell couldn't save, taken out again in the editor, stays out.
    @Test func undoingUnsavedTextInTheEditor() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox", city: "Salem"))
        let opened = try #require(session.operatorToEdit("K7DEF"))
        session.holdOperatorEdit("Bend", in: .init(call: "K7DEF", field: .city))
        session.saveOperator(opened)
        #expect(session.commitOperatorEdits() == nil && stored("K7DEF", in: session)?.city == "Salem")
    }

    /// Put away and shown again: only what came from the directory follows it.
    @Test func aRowFromQRZFollowsTheDirectoryForTheRest() async throws {
        FakeQRZ.reset(["K7ABC": .init(first: "Ann", last: "Baker", city: "Salem", state: "OR")])
        let session = await runningNet()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", county: "Marion", notes: "Old"))
        type("K7ABC", in: session)
        let id = session.batch.rows[0].id
        session.batch.refreshFromQRZ(id)
        await session.batch.pendingLookups()
        session.batch.type("Annie", in: .nickname, of: id)
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "A Baker", nickname: "AB", city: "Bend", county: "Deschutes"))
        session.presentAddCheckIn()
        let row = session.batch.rows[0]
        #expect([row.firstName, row.nickname, row.city, row.county, row.notes] == ["Ann", "Annie", "Salem", "Deschutes", ""])
    }

    @Test func namesAreFilledInWhole() async throws {
        FakeQRZ.reset(["K7ABC": .init(city: "Salem", state: "OR")])        // no name
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", firstName: "Ann", lastName: "Baker"))
        session.saveOperator(UserEntry(callSign: "K7CLB", name: "Salem Radio Club", lastName: "Salem Radio Club"))
        let grid = session.additions
        // Half typed by hand, where QRZ has nothing: the other half stays.
        grid.typeCallSign("K7ABC", of: grid.rows[0].id)
        grid.refreshFromQRZ(grid.rows[0].id)
        await grid.pendingLookups()
        #expect(grid.rows[0].lastName == "Baker" && grid.rows[0].city == "Salem")     // shown as it will be saved
        grid.type("Annie", in: .firstName, of: grid.rows[0].id)
        // Typed before the call sign, and replaced by a name with no first half.
        grid.type("Bob", in: .firstName, of: grid.rows[1].id)
        grid.typeCallSign("K7CLB", of: grid.rows[1].id)
        #expect(grid.rows[1].firstName == "" && grid.rows[1].lastName == "Salem Radio Club")
        session.writeAdditions()
        #expect(stored("K7ABC", in: session)?.name == "Annie Baker")
        #expect(stored("K7CLB", in: session)?.name == "Salem Radio Club")
    }

    /// The rest of the name is still QRZ's to give only if none of it was typed.
    @Test func aNameBeingTypedDuringARefreshIsNotMixed() async throws {
        FakeQRZ.reset(["K7ABC": .init(first: "Carl", last: "Jones", city: "Bend", state: "OR")])
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Dr. Ann Baker", firstName: "Ann", lastName: "Baker"))
        for (field, text, name) in [(CheckInBatch.Field.firstName, "Annie", "Annie Baker"), (.notes, "Mobile", "Carl Jones")] {
            FakeQRZ.holdLookups()
            let refresh = Task { await session.refreshOperator("K7ABC") }
            try await until { FakeQRZ.waitingCount == 1 }
            session.holdOperatorEdit(text, in: .init(call: "K7ABC", field: field))
            FakeQRZ.releaseLookups()
            #expect(await refresh.value == nil)
            session.commitOperatorEdits()
            #expect(stored("K7ABC", in: session)?.name == name)
        }
    }

    @Test func typingDuringARefreshWins() async throws {
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", city: "Salem", county: "Marion"))
        FakeQRZ.holdLookups()
        let refresh = Task { await session.refreshOperator("K7ABC") }
        try await until { FakeQRZ.waitingCount == 1 }
        session.holdOperatorEdit("Bend", in: .init(call: "K7ABC", field: .city))
        session.holdOperatorEdit("Mobile", in: .init(call: "K7ABC", field: .notes))        // so the city is saved
        FakeQRZ.releaseLookups()
        #expect(await refresh.value == nil)
        session.commitOperatorEdits()
        let saved = try #require(stored("K7ABC", in: session))
        #expect([saved.city, saved.county, saved.notes] == ["Bend", "Multnomah", "Mobile"])
    }

    @Test func theEditorOpensWithTextThatCouldNotBeSaved() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox", city: "Salem"))
        // Held, as after a failure; there is nothing here to make one happen
        // that would still let the entry be read.
        let city = NetSession.DirectoryCell(call: "K7DEF", field: .city)
        session.holdOperatorEdit("Bend", in: city)
        var draft = try #require(session.operatorToEdit("K7DEF"))
        #expect(draft.entry.city == "Bend" && !draft.isChanged && session.heldText(in: city) == nil)
        draft.entry.street = "1 Main St"
        session.saveOperator(draft)
        #expect(stored("K7DEF", in: session)?.city == "Bend" && stored("K7DEF", in: session)?.street == "1 Main St")
    }

    @Test func quittingAsksAboutAnOperatorBeingEdited() {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker"))
        #expect(session.mayGiveUpOperatorDraft { _ in .cancel })
        let opened = UserEntry(callSign: "K7ABC", name: "Ann Baker", firstName: "Ann", lastName: "Baker")
        var edited = opened
        (edited.firstName, edited.street) = ("Anne", "1 Main St")
        session.operatorDraft = .init(original: opened, entry: edited)
        #expect(!session.mayGiveUpOperatorDraft { _ in .cancel })
        #expect(session.mayGiveUpOperatorDraft { _ in .discard })
        #expect(stored("K7ABC", in: session)?.street == "")
        #expect(session.mayGiveUpOperatorDraft { _ in .save })
        #expect(stored("K7ABC", in: session)?.street == "1 Main St" && stored("K7ABC", in: session)?.name == "Anne Baker")
    }

    /// A check-in, or Add Operators, can change someone while the editor is open.
    @Test func theEditorSavesOnlyWhatWasChangedInIt() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", city: "Salem", notes: "Old"))
        let opened = try #require(session.operatorToEdit("K7ABC"))
        session.additions.typeCallSign("K7ABC", of: session.additions.rows[0].id)
        session.additions.type("Has generator", in: .notes, of: session.additions.rows[0].id)
        session.writeAdditions()
        var edited = opened
        edited.entry.city = "Bend"
        session.saveOperator(edited)
        let saved = try #require(stored("K7ABC", in: session))
        #expect([saved.name, saved.city, saved.notes] == ["Ann Baker", "Bend", "Has generator"])
    }

    /// Text that couldn't be saved is tried again, but not over something newer.
    @Test func anOldEditDoesNotReplaceANewerOne() throws {
        let session = signedOut()
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox"))
        let users = folder.appendingPathComponent("users.sqlite"), away = folder.appendingPathComponent("away")
        try FileManager.default.moveItem(at: users, to: away)
        session.holdOperatorEdit("Bend", in: .init(call: "K7DEF", field: .city))
        #expect(session.commitOperatorEdits() != nil)
        try FileManager.default.moveItem(at: away, to: users)
        // Nor may opening the database again leave it waiting to do so.
        session.useDatabase(at: folder)
        session.saveOperator(UserEntry(callSign: "K7DEF", name: "Dee Fox", city: "Salem"))
        session.commitOperatorEdits()
        #expect(stored("K7DEF", in: session)?.city == "Salem")
    }

    @Test func whatIsBeingTypedInTheDirectoryIsUsedAtOnce() async throws {
        let session = await runningNet()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", city: "Portland"))
        let notes = NetSession.DirectoryCell(call: "K7ABC", field: .notes)
        session.holdOperatorEdit("Heard on 2m", in: notes)
        #expect(session.operatorToEdit("K7ABC")?.entry.notes == "Heard on 2m")
        session.holdOperatorEdit("On 70cm", in: notes)
        type("K7ABC", in: session)
        #expect(session.batch.rows[0].notes == "On 70cm")
        session.holdOperatorEdit("Gone", in: notes)
        session.deleteOperator(callSign: "K7ABC")
        #expect(session.heldText(in: notes) == nil)
        #expect(session.commitOperatorEdits() == nil && stored("K7ABC", in: session) == nil)
    }

    @Test func addingNeedsACallSign() async {
        let session = signedOut()
        session.additions.type("Bob", in: .firstName, of: session.additions.rows[0].id)
        #expect(await session.saveAdditions()?.contains("Row 1") == true)
        #expect(session.operatorCount == 0)
    }

    @Test func refreshingAnOperatorKeepsNicknameAndNotes() async throws {
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "", nickname: "Annie", notes: "Liaison"))
        #expect(await session.refreshOperator("K7ABC") == nil)
        let saved = try #require(stored("K7ABC", in: session))
        #expect([saved.name, saved.nickname, saved.notes, saved.city] == ["Ann Baker", "Annie", "Liaison", "Portland"])
        session.saveOperator(UserEntry(callSign: "K7ZZZ", name: "Zed"))
        #expect(await session.refreshOperator("K7ZZZ")?.contains("No QRZ record") == true)
    }

    @Test func refreshingLosesNothing() async throws {
        FakeQRZ.reset(["KJ7OLD": .init(first: "Pat", last: "Lee", city: "Bend", state: "OR", now: "W7NEW")])
        let session = await signedIn()
        session.saveOperator(UserEntry(callSign: "KJ7OLD", name: "", nickname: "Patty", street: "1 Main St", county: "Marion"))
        // QRZ answers under a new call sign and has no county or street.
        #expect(await session.refreshOperator("KJ7OLD") == nil)
        #expect(session.operatorRows().map(\.callSign) == ["KJ7OLD"])
        let saved = try #require(stored("KJ7OLD", in: session))
        #expect([saved.name, saved.nickname, saved.street, saved.city, saved.county]
                == ["Pat Lee", "Patty", "1 Main St", "Bend", "Marion"])

        try FileManager.default.removeItem(at: folder.appendingPathComponent("users.sqlite"))
        #expect(await session.refreshOperator("KJ7OLD")?.contains("Could not read KJ7OLD") == true)
    }

    // MARK: Databases

    @Test func everyDirectoryWriteBumpsTheRevision() async {
        let session = await runningNet()
        await checkIn("K7ABC", to: session)
        let before = session.databaseRevision
        await checkIn("K7ABC", to: session)      // already known: an UPDATE, not an INSERT
        #expect(session.databaseRevision > before)
    }

    @Test func startsWithoutTouchingTheRealDataFolder() {
        let session = signedOut()
        #expect(session.outputDirectory.path == folder.path)
        #expect(session.databaseError == nil)
        #expect(!session.isSignedIn)
    }
}

/// The spreadsheet's own behaviour, with a directory and QRZ of its own.
@Suite("Check-in spreadsheet", .timeLimit(.minutes(1)))
@MainActor
final class CheckInBatchTests {
    private var asked: [String] = []
    private var local: [String: UserEntry] = [
        "K7ABC": UserEntry(callSign: "K7ABC", name: "Ann Baker", nickname: "Annie", city: "Portland",
                           county: "Multnomah", state: "OR", notes: "Liaison"),
        "K7NIC": UserEntry(callSign: "K7NIC", name: "", nickname: "Nick", notes: "Mobile"),
    ]
    private lazy var batch = CheckInBatch(
        directory: { [weak self] in self?.local[$0] },
        qrz: { [weak self] call in
            self?.asked.append(call)
            guard ["K7DEF", "K7NIC", "K7ABC"].contains(call) else { return .miss("No record") }
            return .found(HamRecord(callSign: call, name: "Dee Fox", firstName: "Dee", lastName: "Fox",
                                    street: "9 Rd", city: "Bend", county: "Unknown", state: "OR"))
        },
        pause: .milliseconds(40))

    private func typeOut(_ call: String, row: Int = 0) {
        for end in 1...call.count { batch.typeCallSign(String(call.prefix(end)), of: batch.rows[row].id) }
    }

    @Test func directoryAnswersAtOnceWithoutAskingQRZ() {
        typeOut("K7ABC")
        #expect(batch.rows[0].firstName == "Ann")
        #expect(batch.rows[0].nickname == "Annie")
        #expect(batch.rows[0].notes == "Liaison")
        #expect(batch.rows[0].lookup == .local)
        #expect(asked.isEmpty)
    }

    @Test func qrzIsAskedOnceAfterAPause() async {
        typeOut("K7DEF")
        #expect(asked.isEmpty)
        await batch.pendingLookups()
        #expect(asked == ["K7DEF"])                          // not K7D or K7DE on the way
        #expect(batch.rows[0].lastName == "Fox")
        #expect(batch.rows[0].county == "")                  // QRZ's "Unknown" is a blank cell
        #expect(batch.rows[0].lookup == .qrz)

        typeOut("K7DEF", row: 1)                             // remembered, though not yet saved
        await batch.pendingLookups()
        #expect(asked == ["K7DEF"])
        #expect(batch.rows[1].lastName == "Fox")
        #expect(batch.repeats == [batch.rows[1].id])
    }

    /// A directory row with only a nickname and notes still goes to QRZ, and
    /// keeps both.
    @Test func thinDirectoryRowIsCompletedFromQRZ() async {
        typeOut("K7NIC")
        #expect(batch.rows[0].nickname == "Nick")
        await batch.pendingLookups()
        #expect(batch.rows[0].nickname == "Nick")
        #expect(batch.rows[0].notes == "Mobile")
        #expect(batch.rows[0].city == "Bend")
    }

    @Test func slowAnswerDoesNotReplaceWhatWasTypedMeanwhile() async {
        typeOut("K7DEF")
        batch.type("Deedee", in: .firstName, of: batch.rows[0].id)
        await batch.pendingLookups()
        #expect(batch.rows[0].firstName == "Deedee")
        #expect(batch.rows[0].lastName == "Fox")
    }

    @Test func changingTheCallSignChangesTheRest() async {
        typeOut("K7ABC")
        let id = batch.rows[0].id
        batch.type("Has traffic", in: .notes, of: id)
        batch.type("Anne", in: .firstName, of: id)
        batch.typeCallSign("K7DEF", of: id)
        #expect(batch.rows[0].city == "")                    // Ann's details go at once
        #expect(batch.rows[0].nickname == "")
        await batch.pendingLookups()
        #expect(batch.rows[0].firstName == "Dee")            // even a name typed for the old one
        #expect(batch.rows[0].notes == "Has traffic")        // but notes typed here stay
    }

    @Test func unknownStationSaysSoAndCanBeTypedByHand() async {
        typeOut("K7ZZZ")
        batch.type("Zed", in: .firstName, of: batch.rows[0].id)
        await batch.pendingLookups()
        #expect(batch.rows[0].lookup == .notFound("No record"))
        #expect(batch.rows[0].firstName == "Zed")
    }

    @Test func refreshAsksQRZButKeepsNicknameAndNotes() async {
        typeOut("K7ABC")
        batch.refreshFromQRZ(batch.rows[0].id)
        await batch.pendingLookups()
        #expect(asked == ["K7ABC"])
        #expect(batch.rows[0].firstName == "Dee")
        #expect(batch.rows[0].nickname == "Annie")
        #expect(batch.rows[0].notes == "Liaison")
    }

    @Test func removingARowDropsItsLookup() async {
        typeOut("K7DEF")
        batch.remove(batch.rows[0].id)
        await batch.pendingLookups()
        try? await Task.sleep(for: .milliseconds(100))       // well past the pause
        #expect(asked.isEmpty)
        #expect(batch.entered.isEmpty)
    }

    @Test func thereIsAlwaysAnEmptyRow() {
        for n in 0..<12 { batch.type("x", in: .notes, of: batch.rows[n].id) }
        #expect(batch.rows.count == 13)
        #expect(batch.rows.last?.isBlank == true)
    }

    /// The counts are kept rather than worked out on demand, so they must
    /// follow every way a row can change.
    @Test func countsFollowEveryChange() async {
        func check(_ what: String) {
            #expect(batch.enteredCount == batch.entered.count, "\(what)")
            #expect(batch.waitingCount == batch.rows.count { !$0.normalizedCall.isEmpty }, "\(what)")
        }
        check("new")
        typeOut("K7ABC"); check("known call")
        #expect(batch.waitingCount == 1)
        typeOut("K7DEF", row: 1); await batch.finishLookups(); check("from QRZ")
        batch.type("Bob", in: .firstName, of: batch.rows[2].id); check("details only")
        #expect(batch.enteredCount == 3 && batch.waitingCount == 2)
        batch.setAnnouncement(true, of: batch.rows[3].id); check("ticked")
        batch.setReceivingStation(true, of: batch.rows[4].id); check("NTS")
        batch.setReceivingStation(true, of: batch.rows[0].id); check("NTS moved")
        #expect(batch.rows.filter(\.isReceivingStation).map(\.id) == [batch.rows[0].id])
        batch.typeCallSign("", of: batch.rows[1].id); check("call sign cleared")
        batch.refreshFromQRZ(batch.rows[0].id); await batch.pendingLookups(); check("refreshed")
        batch.remove(batch.rows[0].id); check("removed")
        batch.clear(); check("cleared")
        #expect(batch.enteredCount == 0 && batch.waitingCount == 0)

        var row = CheckInBatch.Row(editing: CheckIn(callSign: " k7abc ", firstName: "Ann", lastName: "Baker", city: "", county: ""),
                                   isReceivingStation: false)
        #expect(row.normalizedCall == "K7ABC")
        row.hasAnnouncement = true
        let edit = CheckInBatch(directory: { _ in nil }, qrz: { _ in .miss("") }, editing: (UUID(), row))
        #expect(edit.waitingCount == 1 && edit.enteredCount == 1)
    }

    /// Whatever order things are done in, what was typed is never replaced
    /// without being asked for, and what is shown is what is saved.
    @Test func whatIsTypedIsKeptAndWhatIsShownIsSaved() async {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        typealias Field = CheckInBatch.Field
        let calls = ["K7ABC", "K7DEF", "K7GHI"]

        for seed in 1...3_000 as ClosedRange<UInt64> {
            var dice = Dice(state: seed), steps: [String] = []
            func chance(_ n: Int) -> Bool { Int.random(in: 0..<n, using: &dice) == 0 }
            func text(_ from: String) -> String { chance(4) ? "" : from + String(Int.random(in: 1...3, using: &dice)) }
            func person(_ from: String, _ call: String) -> UserEntry {
                let (first, last) = (text(from + "F"), text(from + "L"))
                return UserEntry(callSign: call, name: .fullName(first, last), firstName: first, lastName: last,
                                 nickname: text(from + "N"), street: text(from + "S"), city: text(from + "C"),
                                 county: text(from + "Y"), state: text(from + "T"), notes: text(from + "O"))
            }
            var known: [String: UserEntry] = [:]
            for call in calls where !chance(3) { known[call] = person("d", call) }
            let answers = Dictionary(uniqueKeysWithValues: calls.filter { _ in !chance(3) }.map { ($0, person("q", $0).record) })
            let batch = CheckInBatch(directory: { known[$0] },
                                     qrz: { call in await Task.yield(); return answers[call].map { .found($0) } ?? .miss("") },
                                     pause: .zero)
            let id = batch.rows[0].id
            var mine: [Field: String] = [:]         // typed, and not since given up
            var asked: [Field: String] = [:]        // what cells held when QRZ was asked again

            for _ in 0..<Int.random(in: 3...12, using: &dice) {
                switch Int.random(in: 0..<8, using: &dice) {
                case 0...2:
                    let field = Field.allCases.randomElement(using: &dice)!, value = text("t")
                    steps.append("type \(field) \(value)")
                    if batch.rows[0][keyPath: field.keyPath] != value { mine[field] = value }
                    // Put back as it was, it is QRZ's to answer for again.
                    if asked[field] == value { mine[field] = nil }
                    batch.type(value, in: field, of: id)
                case 3:
                    let call = calls.randomElement(using: &dice)!
                    steps.append("call \(call)")
                    if batch.rows[0].normalizedCall != call { (mine, asked) = (mine.filter { !$0.key.isFromRecord }, [:]) }
                    batch.typeCallSign(call, of: id)
                case 4:
                    steps.append("refresh")
                    if !batch.rows[0].normalizedCall.isEmpty {
                        mine = mine.filter { !$0.key.isFromRecord }
                        for field in Field.allCases where field.isFromRecord { asked[field] = batch.rows[0][keyPath: field.keyPath] }
                    }
                    batch.refreshFromQRZ(id)
                case 5:
                    let call = calls.randomElement(using: &dice)!
                    steps.append("directory changes \(call)")
                    known[call] = person("n", call)
                case 6:
                    steps.append("shown again")
                    batch.refillFromDirectory()
                default:
                    steps.append("wait")
                    await batch.finishLookups()
                    asked = [:]
                }
            }
            await batch.finishLookups()
            let story: Comment = "seed \(seed): \(steps.joined(separator: ", "))"
            var row = batch.rows[0]
            for (field, value) in mine { #expect(row[keyPath: field.keyPath] == value, story) }

            guard let entry = known[row.normalizedCall] else { continue }
            // The name saved is one of the two, never half of each.
            let saved = row.updating(entry)
            #expect((saved.firstName, saved.lastName) == (row.firstName, row.lastName) || saved.splitName == entry.splitName, story)
            batch.refillFromDirectory()
            row = batch.rows[0]
            let final = row.updating(entry)
            for field in Field.allCases where row.lookup == .local || row.lookup == .qrz {
                #expect(row[keyPath: field.keyPath] == final[keyPath: field.entryKeyPath], "\(field), \(story)")
            }
        }
    }

    @Test func caseAndSpacesDoNotMatter() {
        typeOut(" k7abc")
        #expect(batch.rows[0].callSign == " k7abc")          // not rewritten while typing
        #expect(batch.rows[0].normalizedCall == "K7ABC")
        #expect(batch.rows[0].firstName == "Ann")
    }

    @Test func onlyWholeCallSignsGoToQRZ() {
        for call in ["W7SKW", "K7A", "AA7BQ", "2E0ABC", "3DA0AB", "VE7/W7SKW", "W7SKW/P", "S51AB"] {
            #expect(CheckInBatch.looksLikeCallSign(call), "\(call)")
        }
        for text in ["W", "W7", "W7SKW/", "BOB", "7", "NET1", "W7SKWXY"] {
            #expect(!CheckInBatch.looksLikeCallSign(text), "\(text)")
        }
    }
}
