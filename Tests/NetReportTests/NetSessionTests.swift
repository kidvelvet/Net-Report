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
import Foundation
import NetReportKit
@testable import NetReport

/// Answers QRZ requests from a table of known stations, optionally holding each
/// lookup until the test releases it — which is how "the operator did something
/// else while a lookup was in flight" gets tested.
final class FakeQRZ: URLProtocol {
    struct Station { var first = "", last = "", city = "", county = "", state = "" }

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
            return "<Session><Key>k</Key></Session><Callsign><call>\(call)</call><fname>\(s.first)</fname>"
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

    private func signedOut() -> NetSession {
        NetSession(defaults: defaults, urlSession: FakeQRZ.session, restoringLogin: false)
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

    @discardableResult
    private func add(_ call: String, to session: NetSession, extra: [String] = []) async -> Bool {
        await session.saveCheckIns(
            id: nil, callSign: call, name: "", nickname: "", city: "", county: "", state: "",
            persistentNotes: "", temporaryNotes: "",
            additional: extra.map { .init(callSign: $0) })
    }

    /// Wait for a condition that an in-flight task will bring about.
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), "timed out")
    }

    // MARK: Checking in

    @Test func everyCallSignIsLookedUpOnSave() async {
        let session = await runningNet()
        await add("K7ABC", to: session, extra: ["K7DEF"])
        #expect(session.checkIns.map(\.name) == ["Nora Control", "Ann Baker", "Dee Fox"])
        #expect(session.checkIns.last?.city == "Bend")
    }

    /// Someone nobody knows, at a known operator's radio, is where that
    /// operator is — including when the operator was only looked up on save.
    @Test func unknownExtraStationUsesTheHostsLocation() async throws {
        let session = await runningNet()
        await add("K7ABC", to: session, extra: ["K7ZZZ"])
        let guest = try #require(session.checkIns.last)
        #expect(guest.callSign == "K7ZZZ")
        #expect(guest.city == "Portland")
        #expect(guest.county == "Multnomah")
        #expect(guest.state == "OR")
    }

    /// A guest nobody knows, saved without a lookup, isn't written to the
    /// directory as an empty row that would later hide them from QRZ.
    @Test func unknownStationIsNotStored() async {
        let session = await runningNet()
        await add("K7ZZZ", to: session)
        #expect(session.checkIns.last?.callSign == "K7ZZZ")
        #expect(!session.operatorRows().contains { $0.callSign == "K7ZZZ" })
    }

    @Test func savingWithoutLookUpKeepsWhatTheDirectoryKnows() async throws {
        let session = await runningNet()
        session.saveOperator(UserEntry(callSign: "K7ABC", name: "Ann Baker", nickname: "Annie",
                                       city: "Portland", county: "Multnomah", state: "OR",
                                       persistentNotes: "Liaison"))
        await add("K7ABC", to: session)
        let stored = try #require(session.operatorRows().first { $0.callSign == "K7ABC" })
        #expect(stored.nickname == "Annie")
        #expect(stored.persistentNotes == "Liaison")
        #expect(stored.name == "Ann Baker")
    }

    /// Correcting a logged call sign must not file the first operator's
    /// details under the second — unless nothing is known about the second,
    /// when what is on the form is all there is.
    @Test func correctingACallSignBringsTheRightOperator() async throws {
        let session = await runningNet()
        await add("K7ABC", to: session)
        let logged = try #require(session.checkIns.last)
        let filled = UserEntry(callSign: logged.callSign, name: logged.name, nickname: "Annie",
                               city: logged.city, county: logged.county, state: logged.state,
                               persistentNotes: "Ann's notes")
        func correct(to call: String) async {
            await session.saveCheckIns(
                id: logged.id, callSign: call, name: filled.name, nickname: filled.nickname,
                city: filled.city, county: filled.county, state: filled.state,
                persistentNotes: filled.persistentNotes, temporaryNotes: "", filledFrom: filled)
        }

        await correct(to: "K7DEF")
        let fixed = try #require(session.checkIns.last)
        #expect(fixed.name == "Dee Fox")
        #expect(fixed.city == "Bend")
        #expect(fixed.nickname.isEmpty)
        #expect(fixed.persistentNotes.isEmpty)
        #expect(session.operatorRows().first { $0.callSign == "K7DEF" }?.name == "Dee Fox")

        await correct(to: "K7ZZZ")
        #expect(session.checkIns.last?.name == "Ann Baker")
    }

    /// Clearing a field on an entry that was looked up is a real edit.
    @Test func clearingAFilledFieldSticks() async throws {
        let session = await runningNet()
        let ann = UserEntry(callSign: "K7ABC", name: "Ann Baker", nickname: "Annie", city: "Portland")
        session.saveOperator(ann)
        await session.saveCheckIns(id: nil, callSign: "K7ABC", name: ann.name, nickname: "", city: ann.city,
                                   county: "", state: "", persistentNotes: "", temporaryNotes: "",
                                   filledFrom: ann)
        #expect(session.operatorRows().first { $0.callSign == "K7ABC" }?.nickname == "")
    }

    @Test func retypingAnExtraLineForgetsItsLookup() async throws {
        let session = await runningNet()
        var line = NetSession.AdditionalStation(callSign: "K7ABC")
        line.lookup = .init(callSign: "K7ABC", entry: UserEntry(callSign: "K7ABC", name: "Ann", nickname: "Annie"),
                            source: .localDirectory)
        line.nickname = "Annie"
        line.dropStaleLookup()
        #expect(line.nickname == "Annie")        // still the same call sign
        line.callSign = "K7DEF"
        line.dropStaleLookup()
        #expect(line.nickname.isEmpty)
        #expect(line.lookup == nil)
        #expect(await session.lookUp(line)?.entry?.name == "Dee Fox")
    }

    // MARK: Reports

    @Test func lateCheckInMakesTheNetUnsavedAgain() async {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.generateReport()
        #expect(!session.hasUnsavedNet)
        await add("K7ABC", to: session)
        #expect(session.hasUnsavedNet)
        #expect(session.saveUnsavedReports())
        #expect(!session.hasUnsavedNet)
        #expect(session.reportCount == 2)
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
        #expect(session.reportCount == 2)
        #expect(FileManager.default.fileExists(atPath: try #require(session.lastResult).checkinListURL.path))
    }

    @Test func reportCanBeRemadeInANewlyChosenFolder() async throws {
        let session = await runningNet()
        session.receivingStation = "W1AW"
        await session.generateReport()
        let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: true)
        session.setCheckinListDirectory(elsewhere)
        await session.generateReport()
        #expect(session.reportCount == 2)
        #expect(session.lastResult?.checkinListURL.deletingLastPathComponent().lastPathComponent == "elsewhere")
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
        let save = Task { await add("K7ABC", to: session, extra: ["K7DEF"]) }
        try await until { FakeQRZ.waitingCount == 1 }
        session.resetNet()
        FakeQRZ.releaseLookups()
        _ = await save.value
        #expect(session.checkIns.isEmpty)
        #expect(session.log.isEmpty)
    }

    // MARK: Databases

    @Test func everyDirectoryWriteBumpsTheRevision() async {
        let session = await runningNet()
        await add("K7ABC", to: session)
        let before = session.databaseRevision
        await add("K7ABC", to: session)          // already known: an UPDATE, not an INSERT
        #expect(session.databaseRevision > before)
    }

    @Test func startsWithoutTouchingTheRealDataFolder() {
        let session = signedOut()
        #expect(session.outputDirectory.path == folder.path)
        #expect(session.databaseError == nil)
        #expect(!session.isSignedIn)
    }
}
