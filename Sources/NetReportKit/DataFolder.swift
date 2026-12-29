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
import SQLite3

/// A look at a folder that may hold Net Report's databases, without opening them
/// for use: nothing is created or changed by asking.
public enum DataFolder {
    public static let reportsFile = "netreport.sqlite"
    public static let operatorsFile = "users.sqlite"

    public struct Summary: Sendable, Equatable {
        /// Nil when the file is there but can't be read.
        public var operators: Int?
        public var reports: Int?
        public var lastChanged: Date?
    }

    /// The newest file of each kind made with Back Up….
    public struct Backups: Sendable, Equatable {
        public var operators: URL?
        public var reports: URL?
    }

    public enum Contents: Sendable, Equatable {
        /// Not there: deleted, or on a drive or share that isn't connected.
        case unavailable
        /// There, but nothing could be saved in it.
        case readOnly
        case databases(Summary)
        /// Only backup copies, under their own names.
        case backups(Backups)
        case empty
    }

    public static func inspect(_ folder: URL) -> Contents {
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            return .unavailable
        }
        guard files.isWritableFile(atPath: folder.path) else { return .readOnly }

        let operators = folder.appendingPathComponent(operatorsFile)
        let reports = folder.appendingPathComponent(reportsFile)
        let found = [operators, reports].filter { files.fileExists(atPath: $0.path) }
        if !found.isEmpty {
            guard found.allSatisfy({ files.isWritableFile(atPath: $0.path) }) else { return .readOnly }
            // One without the other is fine: opening the folder creates it.
            return .databases(Summary(
                operators: found.contains(operators) ? count("users", in: operators) : 0,
                reports: found.contains(reports) ? count("net_reports", in: reports) : 0,
                lastChanged: found.compactMap(changed).max()))
        }

        let backups = findBackups(in: folder)
        return backups == Backups() ? .empty : .backups(backups)
    }

    /// Set a folder up from the backup copies in it, leaving those as they are.
    /// Each is vetted as Import Backup does. On failure nothing is left behind.
    public static func makeDatabases(from backups: Backups, in folder: URL) throws {
        let operators = folder.appendingPathComponent(operatorsFile)
        let reports = folder.appendingPathComponent(reportsFile)
        guard ![operators, reports].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw DatabaseError.open("\(folder.path) already has a database.")
        }
        do {
            let users = try UserDatabase(path: operators.path)
            if let backup = backups.operators { try users.restore(from: backup) }
            let log = try NetDatabase(path: reports.path)
            if let backup = backups.reports { try log.restore(from: backup) }
        } catch {
            for file in [operators, reports] { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    // MARK: Reading

    private static func changed(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// Backups have a date in their name and can be renamed, so they are known
    /// by what is in them.
    private static func findBackups(in folder: URL) -> Backups {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "sqlite" }
            .map { (url: $0, date: changed($0) ?? .distantPast) }
            .sorted { $0.date > $1.date }
            .prefix(200)
        var backups = Backups()
        for file in files {
            if backups.operators == nil, count("users", in: file.url) != nil { backups.operators = file.url }
            if backups.reports == nil, count("net_reports", in: file.url) != nil { backups.reports = file.url }
            if backups.operators != nil, backups.reports != nil { break }
        }
        return backups
    }

    /// How many rows a table has. Nil when this isn't a database holding one.
    /// `table` is always a literal from this file.
    private static func count(_ table: String, in file: URL) -> Int? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 1_000)
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF;", nil, nil, nil)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT count(*) FROM \(table);", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(stmt, 0))
    }
}
