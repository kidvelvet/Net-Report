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

/// A station record as returned by the QRZ XML callsign database.
///
/// Mirrors the fields the original `ham_lookup.py` pulled from QRZ. Missing
/// fields fall back to `"Unknown"`, matching the Python behaviour so downstream
/// report rows are never blank.
public struct HamRecord: Sendable, Equatable, Identifiable {
    public var callSign: String
    /// Full name as QRZ reports it, e.g. "Theodore Marks".
    public var name: String
    /// Given name alone ("Theodore"), kept so a nickname can replace just it.
    public var firstName: String
    /// Surname alone ("Marks").
    public var lastName: String
    public var street: String
    public var city: String
    public var county: String
    public var state: String

    public var id: String { callSign }

    public init(
        callSign: String,
        name: String,
        firstName: String = "",
        lastName: String = "",
        street: String,
        city: String,
        county: String,
        state: String
    ) {
        self.callSign = callSign
        self.name = name
        self.firstName = firstName
        self.lastName = lastName
        self.street = street
        self.city = city
        self.county = county
        self.state = state
    }

    /// The name to print, with `nickname` substituted for the given name:
    /// "Theodore Marks" + nickname "Ted" → "Ted Marks".
    ///
    /// Falls back to the full name when no nickname is supplied, and to the
    /// nickname alone when no surname is known.
    public func displayName(nickname: String) -> String {
        let nick = nickname.trimmingCharacters(in: .whitespaces)
        guard !nick.isEmpty else { return name }
        let last = lastName.trimmingCharacters(in: .whitespaces)
        return last.isEmpty ? nick : "\(nick) \(last)"
    }
}

/// A single net check-in row, as shown in the report table.
///
/// `nickname` is the optional free-text token the operator can append after a
/// call sign (e.g. `K7ABC Steve`); it is preserved verbatim, not upper-cased.
public struct CheckIn: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var callSign: String
    public var firstName: String
    public var lastName: String
    public var nickname: String
    public var city: String
    public var county: String
    public var state: String
    /// Kept with the operator in the directory, and filled in again next time.
    public var notes: String
    /// This station has an announcement or QST to read during the net. Applies
    /// to one net and is not stored.
    public var hasAnnouncement: Bool
    /// The announcement has been read on the air. Ticked off during the net.
    public var announcementCompleted: Bool

    public init(
        id: UUID = UUID(),
        callSign: String,
        firstName: String,
        lastName: String,
        nickname: String = "",
        city: String,
        county: String,
        state: String = "",
        notes: String = "",
        hasAnnouncement: Bool = false,
        announcementCompleted: Bool = false
    ) {
        self.id = id
        self.callSign = callSign
        self.firstName = firstName
        self.lastName = lastName
        self.nickname = nickname
        self.city = city
        self.county = county
        self.state = state
        self.notes = notes
        self.hasAnnouncement = hasAnnouncement
        self.announcementCompleted = announcementCompleted
    }

    /// Build a check-in from a directory entry.
    public init(entry: UserEntry) {
        let name = entry.splitName
        self.init(callSign: entry.callSign, firstName: name.first, lastName: name.last,
                  nickname: entry.nickname, city: entry.city, county: entry.county,
                  state: entry.state, notes: entry.notes)
    }

    /// First and last name together, as the report and check-in list show it.
    public var name: String { String.fullName(firstName, lastName) }

    /// Longest text placed in a report cell. A value from a restored database or
    /// a hostile QRZ response is otherwise unbounded, and `wrap` accepts any
    /// single word regardless of width — a multi-megabyte "name" would become
    /// one enormous line and a garbage PDF.
    static let maxCellLength = 2_000

    private static func capped(_ text: String) -> String {
        text.count <= maxCellLength ? text : String(text.prefix(maxCellLength)) + "…"
    }

    /// The row as ordered cells: Call Sign, Name, Nickname, City, County, Notes.
    public var tableRow: [String] {
        [callSign, name, nickname, city, county, notes].map(Self.capped)
    }

    /// Multi-line summary for the activity log, which net control reads from
    /// during the net — so it carries the notes too.
    public var logLine: String {
        var line = "\(callSign) — \(name.meaningful ?? "Unknown")"
        if !nickname.isEmpty { line += " (\(nickname))" }
        let place = [city, county].filter { !$0.isEmpty }.joined(separator: ", ")
        if !place.isEmpty { line += " · \(place)" }
        if hasAnnouncement {
            line += announcementCompleted ? "  ✓ ANNOUNCEMENT (read)" : "  ★ ANNOUNCEMENT"
        }
        if !notes.isEmpty { line += "\n    Notes: \(notes)" }
        return line
    }
}

extension String {
    /// Nil when this carries no real information. Both QRZ and this app fill
    /// missing fields with the literal "Unknown", so that counts as absent —
    /// otherwise "Unknown" would win over a value we actually have.
    public var meaningful: String? {
        let trimmed = trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare("Unknown") != .orderedSame else { return nil }
        return trimmed
    }

    /// "Theodore" + "Marks" → "Theodore Marks", without stray spaces when
    /// either is missing.
    public static func fullName(_ first: String, _ last: String) -> String {
        [first, last].map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The reverse, for a name only known as a whole. The last word is taken as
    /// the surname, so "Theodore K Marks" keeps its middle initial with the
    /// given name, as QRZ has it.
    var splitIntoNames: (first: String, last: String) {
        let words = split(separator: " ").map(String.init)
        guard words.count > 1 else { return (words.first ?? "", "") }
        return (words.dropLast().joined(separator: " "), words.last!)
    }
}
