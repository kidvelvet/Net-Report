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

public enum DatabaseError: Error, LocalizedError {
    case open(String)
    case sql(String)

    public var errorDescription: String? {
        switch self {
        case .open(let m): return "Database open failed: \(m)"
        case .sql(let m):  return "Database error: \(m)"
        }
    }
}

/// Shared SQLite plumbing for the app's databases (`NetDatabase`, `UserDatabase`).
///
/// Each subclass owns one self-contained `.sqlite` file, so a data folder on a
/// synced or network location can be shared between computers. The default
/// rollback journal is kept deliberately — **not** WAL — because WAL needs shared
/// memory and does not work on network filesystems; the rollback journal
/// collapses back to a single file after each commit.
///
/// Not thread-safe: drive one instance from a single actor (the app uses the
/// main actor). These calls are local and fast.
public class SQLiteStore {
    let db: OpaquePointer?
    public let path: String

    /// Tells SQLite to copy bound text immediately (safe with transient buffers).
    let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Open (creating if needed) the database at `path`. Pass `":memory:"` for a
    /// throwaway in-memory database.
    public init(path: String) throws {
        self.path = path
        var handle: OpaquePointer?
        // The data folder may be a share others can write to, and a symlink
        // planted in place of a database would send our writes into whatever
        // SQLite file it points at. Only the file itself is checked: folders
        // above it are often legitimately symlinked (/var, synced folders), which
        // is why SQLITE_OPEN_NOFOLLOW — it rejects any link in the path — isn't used.
        if let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType,
           type == .typeSymbolicLink {
            throw DatabaseError.open("\(path) is a symbolic link, not a database file.")
        }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, handle != nil else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw DatabaseError.open(message)
        }
        db = handle
        // The databases can live on a share used by several Macs. Without a
        // busy timeout, a read that overlaps another machine's write fails at
        // once with "database is locked"; with one, it waits its turn.
        sqlite3_busy_timeout(handle, Self.busyTimeoutMilliseconds)
        // SQLite's documented mitigation against hostile schema in a file we
        // didn't write: stops schema objects from invoking functions that would
        // otherwise be usable from a crafted database. Set before anything
        // reads the schema.
        try exec("PRAGMA trusted_schema=OFF;")
        try exec("PRAGMA foreign_keys=ON;")
        // The same rule a restored backup must pass, for the database files
        // themselves: a file dropped into a shared data folder must not bring
        // triggers that fire on this app's own writes.
        try Self.requireNoExecutableSchema(handle!, describing: "The database at \(path)")
    }

    /// How long a statement waits for another connection's lock to clear.
    static let busyTimeoutMilliseconds: Int32 = 5_000

    deinit {
        sqlite3_close(db)
    }

    /// The database file's URL (nil for an in-memory database).
    public var fileURL: URL? {
        path == ":memory:" ? nil : URL(fileURLWithPath: path)
    }

    /// Write a consistent copy of the database to `destination` using SQLite's
    /// online backup API (safe while the database is open).
    public func backup(to destination: URL) throws {
        guard destination.standardizedFileURL.path != fileURL?.standardizedFileURL.path else {
            throw DatabaseError.open("That is the database in use. Save the backup under another name.")
        }
        try? FileManager.default.removeItem(at: destination)
        var dest: OpaquePointer?
        guard sqlite3_open_v2(destination.path, &dest,
                              SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              dest != nil else {
            let message = dest.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(dest)
            throw DatabaseError.open(message)
        }
        defer { sqlite3_close(dest) }

        guard let backup = sqlite3_backup_init(dest, "main", db, "main") else {
            throw DatabaseError.sql(String(cString: sqlite3_errmsg(dest)))
        }
        sqlite3_backup_step(backup, -1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK else {
            throw DatabaseError.sql(String(cString: sqlite3_errmsg(dest)))
        }
    }

    /// Replace this database's contents with those of a backup file — the
    /// reverse of `backup(to:)`, done in place through SQLite's backup API so
    /// the open connection stays valid.
    ///
    /// The source is fully vetted *before* a page is copied — size, integrity,
    /// absence of triggers/views, and the expected table and columns — so
    /// pointing at a random file, the other database's backup, or a crafted one
    /// fails cleanly instead of replacing the data already here.
    public func restore(from source: URL, requiringTable table: String, columns: [String]) throws {
        if let size = (try? FileManager.default
            .attributesOfItem(atPath: source.path)[.size]) as? Int,
           size > Self.maxBackupBytes {
            throw DatabaseError.sql("That file is far larger than a Net Report backup "
                                    + "should be, so it has not been opened.")
        }

        var src: OpaquePointer?
        guard sqlite3_open_v2(source.path, &src, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let src else {
            let message = src.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(src)
            throw DatabaseError.open(message)
        }
        defer { sqlite3_close(src) }
        sqlite3_exec(src, "PRAGMA trusted_schema=OFF;", nil, nil, nil)

        // Everything below runs against the *source* and must pass before a
        // single page is copied, because a restore replaces this database
        // wholesale — schema included.
        try Self.requireIntact(src)
        try Self.requireNoExecutableSchema(src, describing: "That database")
        try Self.requireTable(table, columns: columns, in: src)

        guard let restore = sqlite3_backup_init(db, "main", src, "main") else {
            throw lastError()
        }
        sqlite3_backup_step(restore, -1)
        let result = sqlite3_backup_finish(restore)
        // Report the source's failure, not the destination's stale message.
        guard result == SQLITE_OK else {
            throw DatabaseError.sql("Could not copy that backup (SQLite error \(result)).")
        }
    }

    /// Largest CSV we will import. A real roster or report log is kilobytes;
    /// this stops a wrong or crafted file from being read whole into memory.
    static let maxImportBytes = 32 * 1024 * 1024

    /// Read a CSV for import, refusing anything far larger than a real one.
    static func readImportFile(_ url: URL) throws -> String {
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int,
           size > maxImportBytes {
            throw DatabaseError.sql("That file is far larger than a Net Report CSV "
                                    + "should be, so it has not been imported.")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Largest backup file we will even open. Far beyond any real net log, and
    /// it stops a huge crafted file from stalling the app mid-copy.
    static let maxBackupBytes = 256 * 1024 * 1024

    /// Refuse a structurally damaged file rather than copying it in.
    private static func requireIntact(_ src: OpaquePointer) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(src, "PRAGMA quick_check;", -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.sql("That file is not a readable SQLite database.")
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let text = sqlite3_column_text(stmt, 0),
              String(cString: text) == "ok" else {
            throw DatabaseError.sql("That database failed SQLite's integrity check, "
                                    + "so it has not been imported.")
        }
    }

    /// A restore copies the schema too, so a crafted file could otherwise
    /// install triggers or views that then fire on this app's own writes.
    /// Net Report's databases are plain tables and indexes; anything else means
    /// the file wasn't produced by Back Up…
    private static func requireNoExecutableSchema(_ src: OpaquePointer, describing what: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            src, "SELECT count(*) FROM sqlite_master WHERE type IN ('trigger','view');",
            -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.sql("That file is not a readable SQLite database.")
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_int64(stmt, 0) == 0 else {
            throw DatabaseError.sql("\(what) defines triggers or views, which Net Report "
                                    + "never creates, so it has not been opened.")
        }
    }

    /// Check the table exists *and* carries the columns this app reads. A table
    /// of the right name but the wrong shape would restore "successfully" and
    /// then fail every query afterwards.
    private static func requireTable(_ table: String,
                                     columns: [String],
                                     in src: OpaquePointer) throws {
        // `table` is a compile-time constant from this module, never user input,
        // so interpolating it into the PRAGMA is safe (PRAGMA takes no binds).
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(src, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK
        else {
            throw DatabaseError.sql("That file is not a readable SQLite database.")
        }
        defer { sqlite3_finalize(stmt) }

        var found: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = sqlite3_column_text(stmt, 1) { found.insert(String(cString: name)) }
        }
        guard !found.isEmpty else {
            throw DatabaseError.sql("That database has no “\(table)” table, so it isn't a "
                                    + "Net Report backup of this kind.")
        }
        let missing = columns.filter { !found.contains($0) }
        guard missing.isEmpty else {
            throw DatabaseError.sql("That database's “\(table)” table is missing "
                                    + "\(missing.joined(separator: ", ")), so it isn't a "
                                    + "Net Report backup.")
        }
    }

    // MARK: - Low-level helpers

    func exec(_ sql: String) throws {
        var errmsg: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errmsg) == SQLITE_OK else {
            let message = errmsg.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(errmsg)
            throw DatabaseError.sql(message)
        }
    }

    /// Run `writes` so that they reach the disk together. Each would otherwise be
    /// flushed on its own, which is slow on a share or a backup drive.
    ///
    /// When the database can't be locked for it, they run one by one, and each
    /// reports its own failure; having waited for the lock once, they don't each
    /// wait again. This throws when they couldn't be kept, in which case none of
    /// them was.
    public func together(_ writes: () -> Void) throws {
        // Immediate, so as to wait for another Mac's write here rather than have
        // one of these refused halfway.
        let isOne = (try? exec("BEGIN IMMEDIATE;")) != nil
        guard isOne else {
            sqlite3_busy_timeout(db, 0)
            writes()
            sqlite3_busy_timeout(db, Self.busyTimeoutMilliseconds)
            return
        }
        writes()
        do {
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError()
        }
        return stmt
    }

    func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    /// Run a query returning a single integer. With `allowNull`, a SQL NULL
    /// result (e.g. MAX over no rows) returns nil.
    func scalarInt(_ sql: String, allowNull: Bool = false) throws -> Int? {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw lastError() }
        if allowNull && sqlite3_column_type(stmt, 0) == SQLITE_NULL { return nil }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: c)
    }

    func lastError() -> DatabaseError {
        DatabaseError.sql(db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error")
    }

    /// Shared formatter for stored timestamps. Built once: `DateFormatter` is
    /// costly to create and is safe to reuse for formatting once configured.
    /// This runs per row during a CSV import, so allocating one each time is a
    /// measurable waste.
    private static let timestampFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fmt
    }()

    /// Current time as the `yyyy-MM-dd HH:mm:ss` string both databases store.
    static func timestampString(_ date: Date = Date()) -> String {
        timestampFormatter.string(from: date)
    }
}
