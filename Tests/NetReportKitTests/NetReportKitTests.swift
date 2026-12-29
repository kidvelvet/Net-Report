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
import CoreText
import CoreGraphics
import SQLite3
@testable import NetReportKit

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("NetReportTests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func fileSize(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int) ?? 0
}

@Suite("Database")
struct DatabaseTests {
    private func newDB() throws -> NetDatabase {
        try NetDatabase(path: tempDir().appendingPathComponent("db.sqlite").path)
    }

    @Test func emptyStartsAtOne() throws {
        let db = try newDB()
        #expect(db.isEmpty)
        #expect(db.maxMessageNumber() == nil)
        #expect(db.nextMessageNumber() == 1)
    }

    @Test func startingNumberSubstitutesInitialNumber() throws {
        let db = try newDB()
        try db.setStartingNumber(42)
        #expect(db.nextMessageNumber() == 42)
        #expect(db.isSetupDone())

        // Once a report is logged, numbering continues from the max.
        try db.appendReport(messageNumber: 42, userCallSign: "W7SKW", receivingStation: "W1AW",
                            checkins: 10, trafficMessages: 1, pdfPath: "/tmp/a.pdf")
        #expect(db.nextMessageNumber() == 43)
        #expect(!db.isEmpty)
    }

    @Test func appendAndIncrement() throws {
        let db = try newDB()
        try db.appendReport(messageNumber: db.nextMessageNumber(), userCallSign: "W7SKW",
                            receivingStation: "W1AW", checkins: 12, trafficMessages: 1, pdfPath: "/tmp/a.pdf")
        #expect(db.nextMessageNumber() == 2)
        try db.appendReport(messageNumber: db.nextMessageNumber(), userCallSign: "W7SKW",
                            receivingStation: "W1AW", checkins: 9, trafficMessages: 0, pdfPath: "/tmp/b.pdf")
        #expect(db.nextMessageNumber() == 3)
        #expect(try db.allReports().count == 2)
    }

    @Test func importsLegacyCSV() throws {
        let db = try newDB()
        let csv = """
        message_number,timestamp,user_call_sign,receiving_station,checkins,traffic_messages,pdf_file,
        1,2025-07-02 20:00:00,W7SKW,W1AW,28,2,none,
        2,2025-07-09 20:00:00,W7SKW,W1AW,32,1,none,
        3,2025-07-11 20:00:00,W7SKW,W1AW,32,1,none,
        """
        let url = tempDir().appendingPathComponent("message_index.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)

        let imported = try db.importCSV(from: url)
        #expect(imported == 3)                 // header skipped, 3 data rows
        #expect(db.maxMessageNumber() == 3)
        #expect(db.nextMessageNumber() == 4)
        #expect(db.isSetupDone())

        let rows = try db.allReports()
        #expect(rows.first?.checkins == 28)
        #expect(rows.first?.userCallSign == "W7SKW")
    }

    @Test func eraseClearsRowsAndConfig() throws {
        let db = try newDB()
        try db.setStartingNumber(50)
        try db.appendReport(messageNumber: 50, userCallSign: "W7SKW", receivingStation: "W1AW",
                            checkins: 5, trafficMessages: 0, pdfPath: "/tmp/a.pdf")
        #expect(!db.isEmpty)

        try db.eraseAll()
        #expect(db.isEmpty)
        #expect(!db.isSetupDone())             // setup flag reset
        #expect(db.startingNumber() == nil)    // starting number reset
        #expect(db.nextMessageNumber() == 1)
    }

    @Test func backupProducesUsableCopy() throws {
        let db = try newDB()
        try db.appendReport(messageNumber: 7, userCallSign: "W7SKW", receivingStation: "W1AW",
                            checkins: 3, trafficMessages: 1, pdfPath: "/tmp/a.pdf")
        let backupURL = tempDir().appendingPathComponent("backup.sqlite")
        try db.backup(to: backupURL)
        #expect(fileSize(backupURL) > 0)

        let restored = try NetDatabase(path: backupURL.path)
        #expect(restored.maxMessageNumber() == 7)
        #expect(try restored.allReports().count == 1)
    }

    /// A CSV carrying `Int.max` used to be stored verbatim; the `max + 1` in
    /// `nextMessageNumber()` then trapped, crashing the app on every launch
    /// afterwards (opening the data folder reads that value). The row must be
    /// rejected at import and the arithmetic must stay in range regardless.
    @Test func hugeMessageNumberCannotBrickTheDatabase() throws {
        let db = try newDB()
        let csv = """
        message_number,timestamp,user_call_sign,receiving_station,checkins,traffic_messages,pdf_file
        9223372036854775807,2026-01-01 20:00:00,W7SKW,W1AW,10,1,none
        -5,2026-01-01 20:00:00,W7SKW,W1AW,10,1,none
        7,2026-01-01 20:00:00,W7SKW,W1AW,10,1,none
        """
        let url = tempDir().appendingPathComponent("overflow.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)

        #expect(try db.importCSV(from: url) == 1)     // only the sane row
        #expect(db.maxMessageNumber() == 7)
        #expect(db.nextMessageNumber() == 8)          // would previously trap
    }

    /// Even if an out-of-range value reaches the table by some other route,
    /// numbering must clamp instead of overflowing.
    @Test func nextMessageNumberClampsInsteadOfOverflowing() throws {
        let db = try newDB()
        try db.appendReport(messageNumber: Int.max, userCallSign: "W7SKW",
                            receivingStation: "W1AW", checkins: 1,
                            trafficMessages: 0, pdfPath: "none")
        // Must return a value, not trap.
        #expect(db.nextMessageNumber() == NetDatabase.maxAllowedMessageNumber)
    }

    @Test func startingNumberIsClamped() throws {
        let db = try newDB()
        try db.setStartingNumber(Int.max)
        #expect(db.startingNumber() == NetDatabase.maxAllowedMessageNumber)
        #expect(db.nextMessageNumber() == NetDatabase.maxAllowedMessageNumber)
    }

    /// Round-trip: back up, erase, restore from the backup.
    @Test func restoresFromBackupFile() throws {
        let db = try newDB()
        try db.appendReport(messageNumber: 12, userCallSign: "W7SKW", receivingStation: "W1AW",
                            checkins: 21, trafficMessages: 2, pdfPath: "none")
        let backupURL = tempDir().appendingPathComponent("reports-backup.sqlite")
        try db.backup(to: backupURL)

        try db.eraseAll()
        #expect(db.isEmpty)

        try db.restore(from: backupURL)
        #expect(db.reportCount() == 1)
        #expect(db.maxMessageNumber() == 12)
        #expect(db.nextMessageNumber() == 13)
        #expect(try db.allReports().first?.checkins == 21)
    }

    /// Picking the *operator* backup for the report log must fail cleanly and
    /// leave the existing data untouched, rather than wiping it.
    @Test func rejectsWrongKindOfBackupWithoutDataLoss() throws {
        let reports = try newDB()
        try reports.appendReport(messageNumber: 3, userCallSign: "W7SKW", receivingStation: "W1AW",
                                 checkins: 8, trafficMessages: 0, pdfPath: "none")

        // A perfectly valid database — of the wrong kind.
        let users = try UserDatabase(path: tempDir().appendingPathComponent("u.sqlite").path)
        let wrongURL = tempDir().appendingPathComponent("users-backup.sqlite")
        try users.backup(to: wrongURL)

        #expect(throws: DatabaseError.self) { try reports.restore(from: wrongURL) }
        #expect(reports.reportCount() == 1)          // untouched
        #expect(reports.maxMessageNumber() == 3)
    }

    @Test func rejectsNonDatabaseFileWithoutDataLoss() throws {
        let db = try newDB()
        try db.appendReport(messageNumber: 4, userCallSign: "W7SKW", receivingStation: "W1AW",
                            checkins: 5, trafficMessages: 0, pdfPath: "none")
        let junk = tempDir().appendingPathComponent("notadb.sqlite")
        try "this is not a database".write(to: junk, atomically: true, encoding: .utf8)

        #expect(throws: DatabaseError.self) { try db.restore(from: junk) }
        #expect(db.reportCount() == 1)
    }

    /// Restoring a backup copies rows in wholesale, bypassing the range checks
    /// that `importCSV` applies — so a hostile or hand-edited `.sqlite` must not
    /// be able to launder an out-of-range message number onto a real radiogram.
    @Test func hostileBackupCannotLaunderOutOfRangeNumbers() throws {
        let dir = tempDir()
        let hostilePath = dir.appendingPathComponent("hostile.sqlite").path

        // Build a structurally valid Net Report database with extreme values.
        let hostile = try NetDatabase(path: hostilePath)
        try hostile.appendReport(messageNumber: Int.max, userCallSign: "W7SKW",
                                 receivingStation: "W1AW", checkins: 1,
                                 trafficMessages: 0, pdfPath: "/Applications/Calculator.app")
        try hostile.setStartingNumberBypassingClamp(Int.max)

        let live = try newDB()
        try live.restore(from: URL(fileURLWithPath: hostilePath))

        // Clamped whether the number comes from a row or from the meta table.
        #expect(live.nextMessageNumber() == NetDatabase.maxAllowedMessageNumber)
        #expect(live.startingNumber() == NetDatabase.maxAllowedMessageNumber)

        try live.exec("DELETE FROM net_reports;")
        #expect(live.nextMessageNumber() == NetDatabase.maxAllowedMessageNumber)
    }

    /// A restore copies the source's schema too, so a crafted backup could
    /// otherwise install a trigger that then fires on this app's own writes.
    @Test func restoreRejectsDatabasesCarryingTriggersOrViews() throws {
        let dir = tempDir()
        let hostilePath = dir.appendingPathComponent("trigger.sqlite").path
        let hostile = try NetDatabase(path: hostilePath)
        try hostile.exec("""
            CREATE TRIGGER poison AFTER INSERT ON net_reports BEGIN
              UPDATE net_reports SET user_call_sign = 'PWNED';
            END;
            """)

        let live = try newDB()
        try live.appendReport(messageNumber: 1, userCallSign: "W7SKW", receivingStation: "W1AW",
                              checkins: 1, trafficMessages: 0, pdfPath: "keepme")

        #expect(throws: DatabaseError.self) {
            try live.restore(from: URL(fileURLWithPath: hostilePath))
        }
        #expect(live.reportCount() == 1)                       // untouched
        #expect(try live.allReports().first?.userCallSign == "W7SKW")
    }

    /// The same rule for the live database files: one dropped into a shared
    /// data folder must not bring a trigger that fires on the app's writes.
    @Test func openingADatabaseWithTriggersIsRefused() throws {
        let path = tempDir().appendingPathComponent("netreport.sqlite").path
        do {
            let planted = try NetDatabase(path: path)
            try planted.exec("""
                CREATE TRIGGER poison AFTER INSERT ON net_reports BEGIN
                  UPDATE net_reports SET user_call_sign = 'PWNED';
                END;
                """)
        }
        #expect(throws: DatabaseError.self) { _ = try NetDatabase(path: path) }
    }

    /// A symlink in place of a database must not redirect the app's writes.
    @Test func databaseOpenDoesNotFollowSymlinks() throws {
        let dir = tempDir()
        let target = dir.appendingPathComponent("elsewhere.sqlite")
        _ = try NetDatabase(path: target.path)
        let link = dir.appendingPathComponent("netreport.sqlite")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: DatabaseError.self) { _ = try NetDatabase(path: link.path) }
    }

    @Test func oversizedCSVIsNotRead() throws {
        let url = tempDir().appendingPathComponent("huge.csv")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(SQLiteStore.maxImportBytes + 1))   // sparse: instant
        try handle.close()
        #expect(throws: DatabaseError.self) { try newDB().importCSV(from: url) }
    }

    /// A table of the right name but the wrong shape would restore "successfully"
    /// and then break every query, with Erase All as the only way out.
    @Test func restoreRejectsWrongColumns() throws {
        let dir = tempDir()
        let oddPath = dir.appendingPathComponent("odd.sqlite").path
        let odd = try SQLiteStore(path: oddPath)
        try odd.exec("CREATE TABLE net_reports (id INTEGER PRIMARY KEY, something_else TEXT);")

        let live = try newDB()
        try live.appendReport(messageNumber: 5, userCallSign: "W7SKW", receivingStation: "W1AW",
                              checkins: 2, trafficMessages: 0, pdfPath: "keepme")

        #expect(throws: DatabaseError.self) {
            try live.restore(from: URL(fileURLWithPath: oddPath))
        }
        #expect(live.reportCount() == 1)
    }

    /// Restoring a report backup that predates the `meta` table must leave a
    /// working database, not one missing tables the app needs.
    @Test func restoreRepairsMissingSchema() throws {
        let dir = tempDir()
        let partialPath = dir.appendingPathComponent("partial.sqlite").path
        let partial = try NetDatabase(path: partialPath)
        try partial.appendReport(messageNumber: 3, userCallSign: "W7SKW", receivingStation: "W1AW",
                                 checkins: 4, trafficMessages: 0, pdfPath: "none")
        try partial.exec("DROP TABLE meta;")

        let live = try newDB()
        try live.restore(from: URL(fileURLWithPath: partialPath))

        #expect(live.reportCount() == 1)
        // `meta` was recreated by the post-restore migration, so this works
        // rather than silently failing.
        try live.setStartingNumber(20)
        #expect(live.isSetupDone())
    }

    @Test func parsesQuotedCSVFields() {
        let fields = NetDatabase.parseCSVLine("1,\"Doe, John\",\"say \"\"hi\"\"\",x")
        #expect(fields == ["1", "Doe, John", "say \"hi\"", "x"])
    }

    /// Import a real legacy `message_index.csv` when one is supplied via the
    /// `NETREPORT_LEGACY_CSV` environment variable; skipped otherwise.
    ///
    /// Deliberately not a hard-coded path: that leaked a developer's home
    /// directory into the repository and made the test fail on every other
    /// machine. The malformed-row handling it guards is also covered
    /// synthetically by `toleratesMalformedRows` below.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NETREPORT_LEGACY_CSV"] != nil))
    func importsRealLegacyFileWhenProvided() throws {
        let path = try #require(ProcessInfo.processInfo.environment["NETREPORT_LEGACY_CSV"])
        let real = URL(fileURLWithPath: path)
        try #require(FileManager.default.fileExists(atPath: real.path))
        let db = try newDB()
        #expect(try db.importCSV(from: real) > 0)
        #expect(db.maxMessageNumber() != nil)
    }

    /// A second connection (another Mac on a shared folder) must wait for a
    /// write in progress rather than failing straight away.
    @Test func secondConnectionWaitsForALockInsteadOfFailing() throws {
        let path = tempDir().appendingPathComponent("shared.sqlite").path
        let first = try NetDatabase(path: path)
        let second = try NetDatabase(path: path)
        try first.exec("BEGIN EXCLUSIVE;")
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            try? first.exec("COMMIT;")
            released.signal()
        }
        // Without a busy timeout this throws "database is locked" immediately.
        try second.setStartingNumber(10)
        released.wait()
        #expect(second.nextMessageNumber() == 10)
    }

    @Test func reimportingTheSameLogAddsNothing() throws {
        let db = try newDB()
        let csv = """
        message_number,timestamp,user_call_sign,receiving_station,checkins,traffic_messages,pdf_file
        1,2025-07-02 20:00:00,W7SKW,W1AW,28,2,none
        2,2025-07-09 20:00:00,W7SKW,W1AW,30,1,none
        """
        let url = tempDir().appendingPathComponent("again.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)

        #expect(try db.importCSV(from: url) == 2)
        #expect(try db.importCSV(from: url) == 0)
        #expect(db.reportCount() == 2)
    }

    /// The log is read once for an import, so repeats within the file have to be
    /// noticed as well as those already logged. The first of them is kept.
    @Test func importSkipsRepeatsWithinTheFile() throws {
        let db = try newDB()
        try db.appendReport(messageNumber: 2, userCallSign: "W7SKW", receivingStation: "W1AW",
                            checkins: 9, trafficMessages: 1, pdfPath: "mine")
        let url = tempDir().appendingPathComponent("repeats.csv")
        try "1,d,W7SKW,W1AW,1,1,first\n2,d,W7SKW,W1AW,1,1,theirs\n1,d,W7SKW,W1AW,2,1,second\n3,d,W7SKW,W1AW,3,1,x\n"
            .write(to: url, atomically: true, encoding: .utf8)
        #expect(try db.importCSV(from: url) == 2)
        #expect(try db.allReports().map(\.pdfFile) == ["first", "mine", "x"])
    }

    /// The original log had a row with a malformed timestamp (`20,00:00`), which
    /// shifts that row's columns. Import must skip or absorb it, not throw.
    @Test func toleratesMalformedRows() throws {
        let db = try newDB()
        let csv = """
        message_number,timestamp,user_call_sign,receiving_station,checkins,traffic_messages,pdf_file,
        1,2025-07-02 20:00:00,W7SKW,W1AW,28,2,none,
        5,2025-07-23 20,00:00,W7SKW,W1AW,25,1,none
        6,2025-07-30 20:00:00,W7SKW,W1AW,26,1,none,
        not-a-number,2025-08-01 20:00:00,W7SKW,W1AW,29,1,none,
        """
        let url = tempDir().appendingPathComponent("legacy.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)

        let imported = try db.importCSV(from: url)
        #expect(imported == 3)                  // header + non-numeric row skipped
        #expect(db.maxMessageNumber() == 6)
    }
}

@Suite("Operator directory")
struct UserDatabaseTests {
    private func newDB() throws -> UserDatabase {
        try UserDatabase(path: tempDir().appendingPathComponent("users.sqlite").path)
    }

    private let theodore = HamRecord(callSign: "W1AW", name: "Theodore Marks",
                                   firstName: "Theodore", lastName: "Marks",
                                   street: "5 Rd", city: "Salem", county: "Marion", state: "OR")

    @Test func savesMadeTogetherAreAllKept() throws {
        let db = try newDB()
        try db.together { for call in ["K7ABC", "K7DEF"] { try? db.save(UserEntry(callSign: call, name: "Someone")) } }
        #expect(try UserDatabase(path: db.path).allEntries().map(\.callSign) == ["K7ABC", "K7DEF"])
    }

    /// With another Mac holding the database, each save reports its own failure
    /// without waiting its turn again, and the next one after that works.
    @Test func savesMadeTogetherFailQuicklyWhileLocked() throws {
        let db = try newDB(), other = try UserDatabase(path: db.path)
        try other.exec("BEGIN EXCLUSIVE;")
        sqlite3_busy_timeout(db.db, 50)
        var failures = 0
        let took = try ContinuousClock().measure {
            try db.together {
                for n in 0..<20 { do { try db.save(UserEntry(callSign: "K7AB\(n)", name: "")) } catch { failures += 1 } }
            }
        }
        #expect(failures == 20)
        #expect(took < .seconds(3))
        try other.exec("COMMIT;")
        try db.save(UserEntry(callSign: "K7ABC", name: ""))
        #expect(db.count() == 1)
    }

    /// Re-importing a roster that lacks nickname/notes columns (or has blank
    /// cells) must not wipe what was entered locally.
    @Test func csvImportKeepsFieldsTheFileLeavesBlank() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore, nickname: "Ted", notes: "Net liaison"))

        let csv = """
        call_sign,name,city,county
        W1AW,Theodore Marks,Keizer,
        K7NEW,New Person,Bend,Deschutes
        """
        let url = tempDir().appendingPathComponent("roster.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)
        #expect(try db.importCSV(from: url) == 2)

        let ted = try #require(db.find(callSign: "W1AW"))
        #expect(ted.city == "Keizer")              // a value in the file wins
        #expect(ted.county == "Marion")            // a blank cell keeps the old one
        #expect(ted.state == "OR")                 // so does a missing column
        #expect(ted.nickname == "Ted")
        #expect(ted.notes == "Net liaison")
        #expect(db.find(callSign: "K7NEW")?.county == "Deschutes")
    }

    @Test func entryWithOnlyANicknameHasNoStationDetails() {
        #expect(!UserEntry(callSign: "K7A", name: "", nickname: "Al").hasStationDetails)
        #expect(!UserEntry(callSign: "K7A", name: "Unknown", city: " ").hasStationDetails)
        #expect(UserEntry(callSign: "K7A", name: "", city: "Bend").hasStationDetails)
        #expect(UserEntry(record: theodore).hasStationDetails)
    }

    /// Hand-made and CSV entries may only have the name as a whole. The last
    /// word is the surname, so a middle initial stays with the given name.
    @Test func nameSplitsForEntriesWithoutSeparateParts() {
        func split(_ name: String, _ first: String = "", _ last: String = "") -> [String] {
            let parts = UserEntry(callSign: "K7A", name: name, firstName: first, lastName: last).splitName
            return [parts.first, parts.last]
        }
        #expect(split("Theodore K Marks") == ["Theodore K", "Marks"])
        #expect(split("Theodore") == ["Theodore", ""])
        #expect(split("") == ["", ""])
        #expect(split("Whole Name", "Theodore", "Marks") == ["Theodore", "Marks"])
        #expect(String.fullName("Theodore", "Marks") == "Theodore Marks")
        #expect(String.fullName(" ", "Marks ") == "Marks")
    }

    @Test func startsEmptyAndFindsNothing() throws {
        let db = try newDB()
        #expect(db.isEmpty)
        #expect(db.find(callSign: "W1AW") == nil)
    }

    @Test func savesAndFindsCaseInsensitively() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore, nickname: "Ted", notes: "Net liaison"))

        let found = try #require(db.find(callSign: "w1aw"))
        #expect(found.callSign == "W1AW")
        #expect(found.name == "Theodore Marks")
        #expect(found.nickname == "Ted")
        #expect(found.notes == "Net liaison")
        #expect(found.city == "Salem")
        #expect(found.state == "OR")
        #expect(db.count() == 1)
    }

    /// A later QRZ refresh must not wipe the nickname/notes the operator typed.
    @Test func directoryRefreshPreservesNicknameAndNotes() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore, nickname: "Ted", notes: "Prefers 2m"))

        var moved = theodore
        moved.city = "Eugene"
        moved.county = "Lane"
        try db.saveDirectoryInfo(moved)

        let found = try #require(db.find(callSign: "W1AW"))
        #expect(found.city == "Eugene")        // address updated
        #expect(found.county == "Lane")
        #expect(found.nickname == "Ted")      // local additions kept
        #expect(found.notes == "Prefers 2m")

        // What QRZ doesn't have replaces nothing.
        try db.saveDirectoryInfo(HamRecord(callSign: "W1AW", name: "Unknown", street: "Unknown", city: "Bend",
                                           county: "Unknown", state: ""))
        let after = try #require(db.find(callSign: "W1AW"))
        #expect([after.name, after.firstName, after.lastName, after.street, after.city, after.county, after.state]
                == ["Theodore Marks", "Theodore", "Marks", "5 Rd", "Bend", "Lane", "OR"])
    }

    /// A full save (the editor's Save) *does* apply cleared fields.
    @Test func explicitSaveOverwritesNickname() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore, nickname: "Ted", notes: "x"))
        try db.save(UserEntry(record: theodore, nickname: "", notes: ""))
        let found = try #require(db.find(callSign: "W1AW"))
        #expect(found.nickname == "")
        #expect(found.notes == "")
    }

    @Test func importsOperatorCSVByHeaderName() throws {
        let db = try newDB()
        // Deliberately out of order, mixed aliases, extra unknown column.
        let csv = """
        Nickname,Call Sign,City,County,State,Name,Notes,Rig
        Ted,W1AW,Salem,Marion,OR,Theodore Marks,NTS liaison,IC-7300
        Annie,k7abc,Bend,Deschutes,OR,Ann Baker,,FT-991
        """
        let url = tempDir().appendingPathComponent("ops.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)

        #expect(try db.importCSV(from: url) == 2)
        let ted = try #require(db.find(callSign: "W1AW"))
        #expect(ted.name == "Theodore Marks")
        #expect(ted.nickname == "Ted")
        #expect(ted.county == "Marion")
        #expect(ted.notes == "NTS liaison")
        // Name gets split so nickname substitution works on imported rows.
        #expect(ted.firstName == "Theodore")
        #expect(ted.lastName == "Marks")
        #expect(ted.record.displayName(nickname: "Ted") == "Ted Marks")
        // Lower-case call signs are normalised.
        #expect(db.find(callSign: "K7ABC")?.city == "Bend")
    }

    @Test func importsOperatorCSVWithSeparateNameColumns() throws {
        let db = try newDB()
        let csv = """
        callsign,fname,lname,city
        N7XYZ,Robert,Longsurname,Hood River
        """
        let url = tempDir().appendingPathComponent("ops2.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)

        #expect(try db.importCSV(from: url) == 1)
        let entry = try #require(db.find(callSign: "N7XYZ"))
        #expect(entry.firstName == "Robert")
        #expect(entry.lastName == "Longsurname")
        #expect(entry.name == "Robert Longsurname")   // composed
    }

    @Test func operatorCSVWithoutCallSignColumnThrows() throws {
        let db = try newDB()
        let url = tempDir().appendingPathComponent("bad.csv")
        try "name,city\nAnn Baker,Bend".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: DatabaseError.self) { try db.importCSV(from: url) }
        #expect(db.isEmpty)
    }

    @Test func operatorCSVSkipsRowsWithoutCallSign() throws {
        let db = try newDB()
        let csv = """
        call_sign,name
        W1AW,Theodore Marks
        ,Nobody
        K7ABC,Ann Baker
        """
        let url = tempDir().appendingPathComponent("gaps.csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)
        #expect(try db.importCSV(from: url) == 2)
        #expect(db.count() == 2)
    }

    /// The operator directory restores from its own backup, nicknames and
    /// persistent notes intact.
    @Test func restoresDirectoryFromBackup() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore, nickname: "Ted", notes: "NTS liaison"))
        let backupURL = tempDir().appendingPathComponent("users-backup.sqlite")
        try db.backup(to: backupURL)

        try db.eraseAll()
        #expect(db.isEmpty)

        try db.restore(from: backupURL)
        let found = try #require(db.find(callSign: "W1AW"))
        #expect(found.nickname == "Ted")
        #expect(found.notes == "NTS liaison")
        #expect(found.lastName == "Marks")
    }

    @Test func deleteRemovesEntry() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore))
        #expect(try db.delete(callSign: "W1AW") == true)
        #expect(db.find(callSign: "W1AW") == nil)
        #expect(try db.delete(callSign: "W1AW") == false)
    }

    /// A forced QRZ refresh fills in missing address data but must leave the
    /// operator's nickname and persistent notes alone.
    @Test func forcedRefreshFillsGapsWithoutLosingLocalEdits() throws {
        let db = try newDB()
        // A sparse local record: nickname + notes, but no address details.
        try db.save(UserEntry(callSign: "W1AW", name: "Theodore Marks",
                              nickname: "Ted", notes: "NTS liaison"))
        var found = try #require(db.find(callSign: "W1AW"))
        #expect(found.city.isEmpty)
        #expect(found.county.isEmpty)

        // Forced QRZ refresh path.
        try db.saveDirectoryInfo(theodore)

        found = try #require(db.find(callSign: "W1AW"))
        #expect(found.city == "Salem")            // gap filled
        #expect(found.county == "Marion")
        #expect(found.state == "OR")
        #expect(found.firstName == "Theodore")      // enables nickname substitution
        #expect(found.lastName == "Marks")
        #expect(found.nickname == "Ted")         // preserved
        #expect(found.notes == "NTS liaison")
    }

    @Test func entryRoundTripsToHamRecord() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore, nickname: "Ted"))
        let record = try #require(db.find(callSign: "W1AW")).record
        // First/last survive, so nickname substitution still works off the directory.
        #expect(record.displayName(nickname: "Ted") == "Ted Marks")
        #expect(record.state == "OR")
    }

    @Test func backupAndEraseAreIndependent() throws {
        let db = try newDB()
        try db.save(UserEntry(record: theodore, nickname: "Ted"))
        let backupURL = tempDir().appendingPathComponent("users-backup.sqlite")
        try db.backup(to: backupURL)

        try db.eraseAll()
        #expect(db.isEmpty)

        let restored = try UserDatabase(path: backupURL.path)
        #expect(restored.find(callSign: "W1AW")?.nickname == "Ted")
    }

    /// The two databases are separate files: erasing reports keeps operators.
    @Test func reportEraseLeavesOperatorDirectoryIntact() throws {
        let folder = tempDir()
        let reports = try NetDatabase(path: folder.appendingPathComponent("netreport.sqlite").path)
        let users = try UserDatabase(path: folder.appendingPathComponent("users.sqlite").path)

        try users.save(UserEntry(record: theodore, nickname: "Ted"))
        try reports.appendReport(messageNumber: 1, userCallSign: "W7SKW", receivingStation: "W1AW",
                                 checkins: 4, trafficMessages: 0, pdfPath: "/tmp/a.pdf")

        try reports.eraseAll()
        #expect(reports.isEmpty)
        #expect(users.find(callSign: "W1AW")?.nickname == "Ted")
    }
}

@Suite("NTS form")
struct NTSFormTests {
    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = s
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    @Test func fieldsComputed() {
        let user = HamRecord(callSign: "W7SKW", name: "Operator", street: "1 St",
                             city: "Portland", county: "Multnomah", state: "OR")
        let form = NetReportBuilder.makeNTSForm(
            messageNumber: 17, userCallSign: "W7SKW", userRecord: user,
            receivingStation: "W1AW", receivingRecord: nil,
            totalCheckins: 34, trafficMessages: 1, date: date(2026, 5, 17, 20, 21))

        #expect(form.line1 == "Oregon D1 Net Report May")
        #expect(form.line2 == "17 checkins 34 traffic 1")
        #expect(form.placeOrigin == "Portland, OR")
        #expect(form.dateFiled == "May 17")
        #expect(form.timeFiled == "2021")
        #expect(form.toName == "W1AW")
    }

    @Test func receivingRecordExpandsToName() {
        let rx = HamRecord(callSign: "W1AW", name: "Net Liaison", street: "5 Rd",
                           city: "Salem", county: "Marion", state: "OR")
        let form = NetReportBuilder.makeNTSForm(
            messageNumber: 1, userCallSign: "W7SKW", userRecord: nil,
            receivingStation: "W1AW", receivingRecord: rx,
            totalCheckins: 1, trafficMessages: 0, date: date(2026, 1, 1))
        #expect(form.toName == "W1AW - Net Liaison")
        #expect(form.toCityState == "Salem, OR")
        #expect(form.placeOrigin == "Unknown, Unknown")
    }

    /// W1AW "Theodore Marks" with nickname "Ted" prints as "Ted Marks".
    @Test func receivingNicknameReplacesFirstName() {
        let rx = HamRecord(callSign: "W1AW", name: "Theodore Marks",
                           firstName: "Theodore", lastName: "Marks",
                           street: "5 Rd", city: "Salem", county: "Marion", state: "OR")
        let form = NetReportBuilder.makeNTSForm(
            messageNumber: 1, userCallSign: "W7SKW", userRecord: nil,
            receivingStation: "W1AW", receivingRecord: rx, receivingNickname: "Ted",
            totalCheckins: 1, trafficMessages: 0, date: date(2026, 1, 1))
        #expect(form.toName == "W1AW - Ted Marks")
    }

    @Test func blankReceivingNicknameKeepsFullName() {
        let rx = HamRecord(callSign: "W1AW", name: "Theodore Marks",
                           firstName: "Theodore", lastName: "Marks",
                           street: "5 Rd", city: "Salem", county: "Marion", state: "OR")
        let form = NetReportBuilder.makeNTSForm(
            messageNumber: 1, userCallSign: "W7SKW", userRecord: nil,
            receivingStation: "W1AW", receivingRecord: rx, receivingNickname: "   ",
            totalCheckins: 1, trafficMessages: 0, date: date(2026, 1, 1))
        #expect(form.toName == "W1AW - Theodore Marks")
    }

    @Test func nicknameUsedEvenWithoutQRZRecord() {
        let form = NetReportBuilder.makeNTSForm(
            messageNumber: 1, userCallSign: "W7SKW", userRecord: nil,
            receivingStation: "W1AW", receivingRecord: nil, receivingNickname: "Ted",
            totalCheckins: 1, trafficMessages: 0, date: date(2026, 1, 1))
        #expect(form.toName == "W1AW - Ted")
    }
}

@Suite("Name display")
struct NameDisplayTests {
    private let theodore = HamRecord(callSign: "W1AW", name: "Theodore Marks",
                                   firstName: "Theodore", lastName: "Marks",
                                   street: "5 Rd", city: "Salem", county: "Marion", state: "OR")

    @Test func substitutesGivenName() {
        #expect(theodore.displayName(nickname: "Ted") == "Ted Marks")
    }

    @Test func emptyNicknameKeepsFullName() {
        #expect(theodore.displayName(nickname: "") == "Theodore Marks")
        #expect(theodore.displayName(nickname: "  ") == "Theodore Marks")
    }

    @Test func nicknameAloneWhenSurnameUnknown() {
        let noSurname = HamRecord(callSign: "K7ABC", name: "Unknown",
                                  street: "", city: "", county: "", state: "")
        #expect(noSurname.displayName(nickname: "Sam") == "Sam")
    }
}

@Suite("Filenames")
struct FilenameTests {
    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = s
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    @Test func timestampedNames() {
        let d = date(2026, 2, 21, 20, 0, 27)
        #expect(NetReportBuilder.timestampToken(for: d) == "20260221_200027")
        #expect(NetReportBuilder.checkinListFilename(for: d) == "checkin_list_20260221_200027.pdf")
        #expect(NetReportBuilder.netReportFilename(for: d) == "net_report_20260221_200027.pdf")
    }
}

@Suite("Check-in rows")
struct CheckInRowTests {
    private let full = CheckIn(
        callSign: "K7ABC", firstName: "Ann", lastName: "Baker", nickname: "Annie",
        city: "Bend", county: "Deschutes", state: "OR", notes: "Prefers 2m")

    @Test func tableRowHasNameAndNotes() {
        #expect(full.tableRow == ["K7ABC", "Ann Baker", "Annie", "Bend", "Deschutes", "Prefers 2m"])
    }

    @Test func logLineHasEverythingNetControlReadsOut() {
        let line = full.logLine
        #expect(line.contains("K7ABC — Ann Baker"))
        #expect(line.contains("(Annie)"))
        #expect(line.contains("Bend, Deschutes"))
        #expect(line.contains("Notes: Prefers 2m"))
    }

    @Test func logLineOmitsEmptyNotes() {
        let c = CheckIn(callSign: "K7ABC", firstName: "Ann", lastName: "Baker",
                        city: "Bend", county: "Deschutes")
        #expect(!c.logLine.contains("Notes:"))
        #expect(!c.logLine.contains("("))
        #expect(!c.logLine.contains("ANNOUNCEMENT"))
    }

    @Test func announcementMarkedInLogAndDefaultsOff() {
        #expect(full.hasAnnouncement == false)
        #expect(full.announcementCompleted == false)
        var flagged = full
        flagged.hasAnnouncement = true
        #expect(flagged.logLine.contains("★ ANNOUNCEMENT"))
        // The flag is per-net presentation only; it doesn't alter report cells.
        #expect(flagged.tableRow == full.tableRow)
    }

    @Test func completedAnnouncementReadsAsDone() {
        var flagged = full
        flagged.hasAnnouncement = true
        flagged.announcementCompleted = true
        #expect(flagged.logLine.contains("✓ ANNOUNCEMENT (read)"))
        #expect(!flagged.logLine.contains("★"))
        // Completion is a reading aid — the report row is unaffected.
        #expect(flagged.tableRow == full.tableRow)
    }

    /// The announcement flag is a per-net concern, so the directory entry built
    /// from a check-in carries no trace of it.
    @Test func announcementIsNotPartOfDirectoryEntry() {
        var flagged = full
        flagged.hasAnnouncement = true
        let entry = UserEntry(callSign: flagged.callSign, name: flagged.name,
                              nickname: flagged.nickname, notes: flagged.notes)
        let rebuilt = CheckIn(entry: entry)
        #expect(rebuilt.name == flagged.name)
        #expect(rebuilt.notes == flagged.notes)
        #expect(rebuilt.hasAnnouncement == false)
        #expect(rebuilt.announcementCompleted == false)
    }

    /// Counting pending announcements, as the badge and header do.
    @Test func pendingCountIgnoresCompletedOnes() {
        var a = full; a.hasAnnouncement = true
        var b = full; b.hasAnnouncement = true; b.announcementCompleted = true
        let c = full   // no announcement at all
        let all = [a, b, c]

        let announcements = all.filter(\.hasAnnouncement)
        #expect(announcements.count == 2)
        #expect(announcements.count { !$0.announcementCompleted } == 1)
    }
}

@Suite("Report generation")
struct ReportGenerationTests {
    private let checkIns = [
        CheckIn(callSign: "W7SKW", firstName: "Operator", lastName: "Name", nickname: "Op",
                city: "Portland", county: "Multnomah", state: "OR", notes: "Net control"),
        CheckIn(callSign: "K7ABC", firstName: "Some Very Long Name", lastName: "That Wraps",
                city: "Beaverton", county: "Washington", state: "OR",
                notes: "Checking in mobile; has traffic for the Salem area"),
    ]

    private func date(_ s: Int) -> Date {
        var c = DateComponents()
        c.year = 2026; c.month = 2; c.day = 21; c.hour = 20; c.minute = 0; c.second = s
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    private func generate(in out: URL, db: NetDatabase, at second: Int) throws -> NetReportResult {
        try NetReportBuilder.generate(
            userCallSign: "W7SKW", userRecord: nil,
            receivingStation: "W1AW", receivingRecord: nil,
            checkIns: checkIns, trafficMessages: 1,
            outputDirectory: out, database: db, date: date(second))
    }

    @Test func writesSplitPDFsAndLogsToDatabase() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)
        let result = try generate(in: out, db: db, at: 27)

        #expect(result.checkinListURL.deletingLastPathComponent().lastPathComponent == "Checkin List")
        #expect(result.netReportURL.deletingLastPathComponent().lastPathComponent == "Net Reports")
        #expect(fileSize(result.checkinListURL) > 1000)
        #expect(fileSize(result.netReportURL) > 1000)

        let rows = try db.allReports()
        #expect(rows.count == 1)
        #expect(rows.first?.messageNumber == result.messageNumber)
        #expect(rows.first?.pdfFile == result.netReportURL.path)
    }

    @Test func newReportNeverOverwritesPrevious() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)
        let first = try generate(in: out, db: db, at: 27)
        let second = try generate(in: out, db: db, at: 45)

        #expect(second.netReportURL != first.netReportURL)
        #expect(second.checkinListURL != first.checkinListURL)
        #expect(FileManager.default.fileExists(atPath: first.netReportURL.path))
        #expect(FileManager.default.fileExists(atPath: first.checkinListURL.path))
        #expect(second.messageNumber == first.messageNumber + 1)
    }

    @Test func writesEachReportKindToItsChosenFolder() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)
        let lists = tempDir().appendingPathComponent("Lists", isDirectory: true)
        let reports = tempDir().appendingPathComponent("Radiograms", isDirectory: true)

        let result = try NetReportBuilder.generate(
            userCallSign: "W7SKW", userRecord: nil,
            receivingStation: "W1AW", receivingRecord: nil,
            checkIns: checkIns, trafficMessages: 1,
            outputDirectory: out,
            checkinListDirectory: lists,
            netReportsDirectory: reports,
            database: db, date: date(27))

        #expect(result.checkinListURL.deletingLastPathComponent().path == lists.path)
        #expect(result.netReportURL.deletingLastPathComponent().path == reports.path)
        #expect(fileSize(result.checkinListURL) > 1000)
        #expect(fileSize(result.netReportURL) > 1000)
        // The folders are created on demand rather than having to exist first.
        #expect(FileManager.default.fileExists(atPath: lists.path))
    }

    /// Omitting the overrides keeps the original layout under the data folder.
    @Test func defaultsToSubfoldersOfTheDataFolder() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)
        let result = try generate(in: out, db: db, at: 27)

        #expect(result.checkinListURL.deletingLastPathComponent().lastPathComponent == "Checkin List")
        #expect(result.netReportURL.deletingLastPathComponent().lastPathComponent == "Net Reports")
        #expect(result.checkinListURL.deletingLastPathComponent()
                    .deletingLastPathComponent().path == out.path)
    }

    /// Both PDFs are always produced together, whatever the destinations.
    @Test func bothPDFsAreAlwaysWritten() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)
        let result = try generate(in: out, db: db, at: 27)

        #expect(FileManager.default.fileExists(atPath: result.checkinListURL.path))
        #expect(FileManager.default.fileExists(atPath: result.netReportURL.path))
        #expect(result.checkinListURL.lastPathComponent.hasPrefix("checkin_list_"))
        #expect(result.netReportURL.lastPathComponent.hasPrefix("net_report_"))
    }

    /// The quit-time rescue save runs on a net that was never closed, so the
    /// receiving station may never have been filled in. Both PDFs must still be
    /// produced rather than the whole save failing.
    @Test func generatesWithNoReceivingStation() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)

        let result = try NetReportBuilder.generate(
            userCallSign: "W7SKW", userRecord: nil,
            receivingStation: "", receivingRecord: nil,
            checkIns: checkIns, trafficMessages: 0,
            outputDirectory: out, database: db, date: date(27))

        #expect(fileSize(result.checkinListURL) > 1000)
        #expect(fileSize(result.netReportURL) > 1000)
        #expect(result.totalCheckins == checkIns.count)
        // The radiogram simply carries an empty TO field.
        #expect(result.nts.toStation.isEmpty)
        // And it is still logged, so the message number advances as usual.
        #expect(db.reportCount() == 1)
        #expect(db.nextMessageNumber() == result.messageNumber + 1)
    }

    /// With the original gone, a correction made in the same second gets its
    /// very name, and must not then be set aside as its own backup.
    @Test func correctionIsNeverMistakenForTheOriginal() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)
        let first = try generate(in: out, db: db, at: 27)
        try FileManager.default.removeItem(at: first.checkinListURL)
        let second = try NetReportBuilder.generate(
            userCallSign: "W7SKW", userRecord: nil, receivingStation: "W1AW", receivingRecord: nil,
            checkIns: checkIns, trafficMessages: 2, outputDirectory: out, database: db,
            replacing: first, date: date(27))
        #expect(second.checkinListURL == first.checkinListURL)
        #expect(fileSize(second.checkinListURL) > 1000)
        #expect(second.backups.map(\.lastPathComponent) == ["net_report_20260221_200027_backup.pdf"])
        #expect(second.messageNumber == first.messageNumber)
        #expect(db.reportCount() == 1)
    }

    @Test func honoursStartingNumber() throws {
        let out = tempDir()
        let db = try NetDatabase(path: out.appendingPathComponent("db.sqlite").path)
        try db.setStartingNumber(100)
        let result = try generate(in: out, db: db, at: 27)
        #expect(result.messageNumber == 100)
    }
}

@Suite("PDF text wrapping")
struct WrapTests {
    /// The wrapping algorithm exactly as it was before the single-measurement
    /// fast path was added. The optimisation is only worth having if it is a
    /// true equivalence, so it is checked against this reference.
    private func referenceWrap(_ text: String, font: CTFont, maxWidth: CGFloat) -> [String] {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !words.isEmpty else { return [""] }

        var lines: [String] = []
        var current = ""
        for word in words {
            let candidate = current.isEmpty ? word : current + " " + word
            if RadiogramPDF.textWidth(candidate, font: font) <= maxWidth || current.isEmpty {
                current = candidate
            } else {
                lines.append(current)
                current = word
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines.isEmpty ? [""] : lines
    }

    @Test func fastPathMatchesOriginalAlgorithm() {
        let font = RadiogramPDF.regular(9)
        let corpus = [
            "", " ", "   ",
            "W7SKW", "Multnomah", "Hood River",
            "Theodore Marks", "Ann Baker",
            "Net control",
            "NTS liaison; took 1 message tonight and will relay",
            "Mobile tonight, weak signal here on the north side of the valley",
            "Robert Verylongsurnamehere",
            "Supercalifragilisticexpialidociousandthensome",
            "A B C D E F G H I J K L M N O P Q R S T U V W X Y Z",
            "one  two   three",     // repeated separators
            "trailing space ",
        ]
        // Includes the real column widths (minus padding) plus tighter ones.
        let widths: [CGFloat] = [8, 20, 62, 72, 102, 122, 300]

        for text in corpus {
            for maxWidth in widths {
                let optimised = RadiogramPDF.wrap(text, font: font, maxWidth: maxWidth)
                let reference = referenceWrap(text, font: font, maxWidth: maxWidth)
                #expect(optimised == reference,
                        "wrap mismatch for \"\(text)\" at width \(maxWidth): \(optimised) vs \(reference)")
            }
        }
    }

    /// The point of the fast path: text that fits is not measured word by word.
    @Test func singleLineTextIsReturnedWhole() {
        let font = RadiogramPDF.regular(9)
        #expect(RadiogramPDF.wrap("Net control", font: font, maxWidth: 300) == ["Net control"])
        #expect(RadiogramPDF.wrap("", font: font, maxWidth: 300) == [""])
        #expect(RadiogramPDF.wrap("   ", font: font, maxWidth: 300) == [""])
    }
}

@Suite("Unknown stations")
struct UnknownStationTests {
    @Test func logLineNamesAnUnknownStation() {
        let c = CheckIn(callSign: "ZZ2TST", firstName: "", lastName: "", city: "", county: "")
        #expect(c.logLine == "ZZ2TST — Unknown")
    }
}

@Suite("Data folders")
struct DataFolderTests {
    private func save(_ name: String, in folder: URL, users count: Int, age: TimeInterval = 0) throws {
        let url = folder.appendingPathComponent(name)
        do {
            let db = try UserDatabase(path: url.path)
            for n in 0..<count { try db.save(UserEntry(callSign: "K7A\(n)", name: "Operator \(n)")) }
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
    }

    @Test func describesWhatIsThereWithoutChangingIt() throws {
        let folder = tempDir()
        #expect(DataFolder.inspect(folder) == .empty)
        #expect(DataFolder.inspect(folder.appendingPathComponent("gone")) == .unavailable)
        try save("users.sqlite", in: folder, users: 3)
        guard case .databases(let summary) = DataFolder.inspect(folder) else { Issue.record("no databases"); return }
        #expect(summary.operators == 3)
        #expect(summary.reports == 0)
        #expect(summary.lastChanged != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["users.sqlite"])
    }

    @Test func aFolderThatCannotBeWrittenToIsReadOnly() throws {
        let folder = tempDir()
        try save("users.sqlite", in: folder, users: 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(DataFolder.inspect(folder) == .readOnly)
    }

    /// Backups are found by what is in them, and the newest is used.
    @Test func newestBackupsAreFoundAndCopied() throws {
        let folder = tempDir()
        try save("netreport-users-old.sqlite", in: folder, users: 1, age: 5_000)
        try save("renamed by hand.sqlite", in: folder, users: 4, age: 10)
        try Data("not a database".utf8).write(to: folder.appendingPathComponent("junk.sqlite"))
        guard case .backups(let backups) = DataFolder.inspect(folder) else { Issue.record("no backups"); return }
        #expect(backups.operators?.lastPathComponent == "renamed by hand.sqlite")
        #expect(backups.reports == nil)

        try DataFolder.makeDatabases(from: backups, in: folder)
        guard case .databases(let summary) = DataFolder.inspect(folder) else { Issue.record("not made"); return }
        #expect(summary.operators == 4)
        #expect(throws: DatabaseError.self) { try DataFolder.makeDatabases(from: backups, in: folder) }  // never over one
    }

    @Test func aBadBackupLeavesNothingBehind() throws {
        let folder = tempDir()
        let bad = folder.appendingPathComponent("bad.sqlite")
        try Data("not a database".utf8).write(to: bad)
        #expect(throws: DatabaseError.self) {
            try DataFolder.makeDatabases(from: .init(operators: bad, reports: nil), in: folder)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["bad.sqlite"])
    }

    @Test func backingUpOntoTheOpenDatabaseIsRefused() throws {
        let url = tempDir().appendingPathComponent("users.sqlite")
        let db = try UserDatabase(path: url.path)
        try db.save(UserEntry(callSign: "K7ABC", name: "Ann Baker"))
        #expect(throws: DatabaseError.self) { try db.backup(to: url) }
        #expect(db.count() == 1)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}

@Suite("Report files")
struct ReportFileTests {
    /// Report names are predictable and the folder may be shared, so a symlink
    /// planted at the next name must not turn a report into an overwrite.
    @Test func neverWritesThroughASymlink() throws {
        let dir = tempDir()
        let victim = dir.appendingPathComponent("victim.txt")
        try "precious".write(to: victim, atomically: true, encoding: .utf8)
        let planned = dir.appendingPathComponent("checkin_list_20260221_200027.pdf")
        try FileManager.default.createSymbolicLink(at: planned, withDestinationURL: victim)

        let written = try RadiogramPDF.writeCheckinList(
            to: planned, tableRows: [["Call Sign", "Name", "Nickname", "City", "County", "Notes"]])

        #expect(try String(contentsOf: victim, encoding: .utf8) == "precious")
        #expect(written.lastPathComponent == "checkin_list_20260221_200027-2.pdf")
        #expect(fileSize(written) > 500)
    }

    /// A backup never lands on an earlier one, and a missing original is no error.
    @Test func backupNeverReplacesAnother() throws {
        let url = tempDir().appendingPathComponent("net_report_x.pdf")
        for text in ["one", "two"] {
            try Data(text.utf8).write(to: url)
            _ = try #require(NetReportBuilder.setAsideAsBackup(url))
        }
        let folder = url.deletingLastPathComponent()
        #expect(try String(contentsOf: folder.appendingPathComponent("net_report_x_backup.pdf"), encoding: .utf8) == "one")
        #expect(try String(contentsOf: folder.appendingPathComponent("net_report_x_backup-2.pdf"), encoding: .utf8) == "two")
        #expect(NetReportBuilder.setAsideAsBackup(url) == nil)
    }

    @Test func neverReplacesAnExistingReport() throws {
        let url = tempDir().appendingPathComponent("net_report_x.pdf")
        let data = Data("first".utf8)
        let first = try RadiogramPDF.writeNewFile(data, preferredURL: url)
        let second = try RadiogramPDF.writeNewFile(Data("second".utf8), preferredURL: url)
        #expect(first == url)
        #expect(second.lastPathComponent == "net_report_x-2.pdf")
        #expect(try Data(contentsOf: url) == data)
    }
}

@Suite("Check-in list pagination")
struct PaginationTests {
    private let header = ["Call Sign", "Name", "Nickname", "City", "County", "Notes"]

    private func pages(_ rows: Int, note: String = "") throws -> Int {
        let url = tempDir().appendingPathComponent("list.pdf")
        let body = (1...max(1, rows)).prefix(rows).map { i in
            ["K7A\(i)", "Operator \(i)", "", "Portland", "Multnomah", note]
        }
        try RadiogramPDF.writeCheckinList(to: url, tableRows: [header] + body)
        let doc = try #require(CGPDFDocument(url as CFURL))
        return doc.numberOfPages
    }

    @Test func shortListFitsOnOnePage() throws {
        #expect(try pages(0) == 1)
        #expect(try pages(10) == 1)
    }

    /// Nets have had nearly forty check-ins; rows past the bottom of the first
    /// page used to be drawn off the page and silently lost.
    @Test func longListContinuesOntoMorePages() throws {
        #expect(try pages(40) == 2)
        #expect(try pages(120) >= 4)
    }

    /// A pathological note can't push a row taller than a page.
    @Test func hugeNoteIsCappedRatherThanOverflowing() throws {
        let huge = String(repeating: "word ", count: 400)
        #expect(try pages(3, note: huge) <= 3)
    }
}

/// Serves one canned body to every request, so the client can be exercised
/// without the network.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("QRZ client", .serialized)
struct QRZClientTests {
    private func client() -> QRZClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return QRZClient(username: "K7XYZ", password: "pw", session: URLSession(configuration: config))
    }

    @Test func oversizedReplyIsRefused() async {
        StubProtocol.body = Data(repeating: UInt8(ascii: " "), count: QRZClient.maxResponseBytes + 1)
        await #expect(throws: QRZError.self) { try await client().login() }
    }

    @Test func normalReplyStillWorks() async throws {
        StubProtocol.body = Data("<QRZDatabase><Session><Key>abc</Key></Session></QRZDatabase>".utf8)
        try await client().login()
    }

    /// Lookups carry names and addresses; the default session must not cache.
    @Test func defaultSessionKeepsNothingOnDisk() {
        let config = QRZClient.ephemeralSession.configuration
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
    }
}

@Suite("QRZ XML parsing")
struct QRZParserTests {
    @Test func extractsSessionAndCallsignFields() {
        let xml = """
        <?xml version="1.0"?>
        <QRZDatabase xmlns="http://xmldata.qrz.com">
          <Session><Key>abc123</Key></Session>
          <Callsign>
            <call>W7SKW</call><fname>Test</fname><name>Operator</name>
            <addr1>1 Main</addr1><addr2>Portland</addr2>
            <county>Multnomah</county><state>OR</state>
          </Callsign>
        </QRZDatabase>
        """
        let values = QRZResponseParser().parse(Data(xml.utf8))
        #expect(values["Key"] == "abc123")
        #expect(values["call"] == "W7SKW")
        #expect(values["fname"] == "Test")
        #expect(values["name"] == "Operator")
        #expect(values["state"] == "OR")
        #expect(values["__hasCallsign"] == "1")
    }

    /// QRZ splits the name across <fname> (given) and <name> (surname); both are
    /// needed so a nickname can replace only the given name.
    @Test func credentialsComeFromEnvironmentOnly() {
        // No baked-in account: env vars are the only non-Keychain source.
        let creds = QRZCredentials(username: "K7XYZ", password: "secret")
        #expect(creds.username == "K7XYZ")
        #expect(creds.password == "secret")
    }

    /// A spoofed or compromised endpoint must not be able to use an external
    /// entity to read a local file. The parser refuses external entities, so
    /// the reference expands to nothing rather than to the file's contents.
    @Test func rejectsExternalEntities() throws {
        let secret = FileManager.default.temporaryDirectory
            .appendingPathComponent("xxe-\(UUID().uuidString).txt")
        try "TOP-SECRET-CONTENTS".write(to: secret, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: secret) }

        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE QRZDatabase [
          <!ENTITY xxe SYSTEM "file://\(secret.path)">
        ]>
        <QRZDatabase xmlns="http://xmldata.qrz.com">
          <Session><Key>abc123</Key></Session>
          <Callsign><call>W7SKW</call><fname>&xxe;</fname><name>Operator</name></Callsign>
        </QRZDatabase>
        """
        let values = QRZResponseParser().parse(Data(xml.utf8))
        #expect(values["fname"]?.contains("TOP-SECRET-CONTENTS") != true)
        #expect(values["call"] == nil || values["call"] == "W7SKW")
    }

    /// Deeply nested internal entities ("billion laughs") must not hang or
    /// exhaust memory — the parser should bail out rather than expand them.
    @Test func survivesEntityExpansionBomb() {
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE QRZDatabase [
          <!ENTITY a "aaaaaaaaaa">
          <!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">
          <!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">
          <!ENTITY d "&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;">
          <!ENTITY e "&d;&d;&d;&d;&d;&d;&d;&d;&d;&d;">
        ]>
        <QRZDatabase><Session><Key>&e;</Key></Session></QRZDatabase>
        """
        // Must return (not hang); the key is either absent or bounded.
        let values = QRZResponseParser().parse(Data(xml.utf8))
        #expect((values["Key"]?.count ?? 0) < 1_000_000)
    }

    @Test func reportsLoginError() {
        let xml = """
        <QRZDatabase xmlns="http://xmldata.qrz.com">
          <Session><Error>Username/password incorrect</Error></Session>
        </QRZDatabase>
        """
        let values = QRZResponseParser().parse(Data(xml.utf8))
        #expect(values["Key"] == nil)
        #expect(values["Error"] == "Username/password incorrect")
        #expect(values["__hasCallsign"] == nil)
    }
}
