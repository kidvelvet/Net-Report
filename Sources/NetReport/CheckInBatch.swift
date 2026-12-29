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
import NetReportKit

/// The rows of the check-in spreadsheet: call signs being taken down but not
/// yet submitted to the net.
///
/// Typing a call sign fills in the rest of its row — from the operator directory
/// at once, or from QRZ after a pause when the directory doesn't know it.
@MainActor
@Observable
final class CheckInBatch {

    /// The columns to the right of the call sign, in the order they appear.
    enum Field: CaseIterable {
        case firstName, nickname, lastName, city, county, state, notes

        var keyPath: WritableKeyPath<Row, String> {
            switch self {
            case .firstName: return \.firstName
            case .nickname:  return \.nickname
            case .lastName:  return \.lastName
            case .city:      return \.city
            case .county:    return \.county
            case .state:     return \.state
            case .notes:     return \.notes
            }
        }

        /// The same column in a directory entry.
        var entryKeyPath: WritableKeyPath<UserEntry, String> {
            switch self {
            case .firstName: return \.firstName
            case .nickname:  return \.nickname
            case .lastName:  return \.lastName
            case .city:      return \.city
            case .county:    return \.county
            case .state:     return \.state
            case .notes:     return \.notes
            }
        }

        /// Looked up by call sign, as opposed to the operator's own nickname
        /// for them and notes about them.
        var isFromRecord: Bool { self != .nickname && self != .notes }
        /// Half of a name, which is only ever changed as a whole.
        var isName: Bool { self == .firstName || self == .lastName }
    }

    /// Where a row's details stand.
    enum Lookup: Equatable {
        case none
        case searching
        case local
        case qrz
        case notFound(String)
        /// Opened from a check-in already logged; nothing to look up unless the
        /// call sign is changed.
        case logged
    }

    struct Row: Identifiable, Equatable {
        let id = UUID()
        var isReceivingStation = false
        var hasAnnouncement = false
        /// As typed. `normalizedCall` is how it is looked up and saved: kept
        /// rather than worked out each time, as every row is asked for it at
        /// every keystroke.
        fileprivate(set) var callSign = "" {
            didSet { normalizedCall = Self.normalize(callSign) }
        }
        private(set) var normalizedCall = ""
        fileprivate(set) var lookup = Lookup.none

        fileprivate(set) var firstName = ""
        fileprivate(set) var nickname = ""
        fileprivate(set) var lastName = ""
        fileprivate(set) var city = ""
        fileprivate(set) var county = ""
        fileprivate(set) var state = ""
        fileprivate(set) var notes = ""

        /// Not a column, but the NTS form wants it, so it is kept for the
        /// directory when the lookup supplied one.
        fileprivate(set) var street = ""
        private var hasQRZStreet = false

        /// Cells typed by hand, which a lookup must leave alone.
        private var typed: Set<Field> = []
        /// What lookups filled in, by column, and for which call sign.
        private var filled: [Field: String] = [:]
        private var filledFor = ""
        /// Which of those came from QRZ, as opposed to the directory.
        private var fromQRZ: Set<Field> = []
        /// A logged check-in keeps its details until something better turns up:
        /// changing its call sign may only be correcting a typing mistake.
        private var keepsDetails = false

        init() {}

        /// A row for changing a check-in that has already been logged.
        init(editing checkIn: CheckIn, isReceivingStation: Bool) {
            self.isReceivingStation = isReceivingStation
            hasAnnouncement = checkIn.hasAnnouncement
            callSign = checkIn.callSign
            normalizedCall = Self.normalize(callSign)       // didSet waits for init
            lookup = .logged
            keepsDetails = true
            put(CheckInBatch.values(of: UserEntry(checkIn: checkIn)))
        }

        private static func normalize(_ call: String) -> String {
            call.trimmingCharacters(in: .whitespaces).uppercased()
        }

        /// True for what was typed here or came from QRZ, as opposed to only having
        /// been copied from the directory. Text that no lookup put there was typed,
        /// even if a change of call sign has since let lookups replace it.
        private func isOwn(_ field: Field) -> Bool {
            typed.contains(field) || fromQRZ.contains(field) || self[keyPath: field.keyPath] != filled[field] ?? ""
        }
        private var hasOwnName: Bool { isOwn(.firstName) || isOwn(.lastName) }

        /// A directory entry with what this row has to add to it: the cells typed
        /// by hand, and what QRZ said if it was asked. The rest was only copied
        /// from the directory, which may have something newer by now.
        func updating(_ known: UserEntry) -> UserEntry {
            var entry = known
            (entry.firstName, entry.lastName) = known.splitName
            for field in Field.allCases where isOwn(field) || field.isName && hasOwnName {
                entry[keyPath: field.entryKeyPath] = self[keyPath: field.keyPath].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if (entry.firstName, entry.lastName) != known.splitName {
                entry.name = .fullName(entry.firstName, entry.lastName)
            }
            if hasQRZStreet { entry.street = street }
            return entry
        }

        /// Everything in the row that is saved, to tell whether it was changed.
        var contents: [String] {
            [normalizedCall, "\(isReceivingStation)", "\(hasAnnouncement)"] + Field.allCases.map { self[keyPath: $0.keyPath] }
        }

        var isBlank: Bool {
            normalizedCall.isEmpty && !isReceivingStation && !hasAnnouncement
                && [firstName, nickname, lastName, city, county, state, notes].allSatisfy {
                    $0.isEmpty || $0.trimmingCharacters(in: .whitespaces).isEmpty
                }
        }

        fileprivate mutating func type(_ value: String, in field: Field) {
            self[keyPath: field.keyPath] = value
            typed.insert(field)
        }

        /// Change the call sign. Returns true when it is now a different one, so
        /// what was filled in for the old one no longer applies.
        fileprivate mutating func retypeCallSign(_ value: String) -> Bool {
            let old = normalizedCall
            callSign = value
            guard normalizedCall != old else { return false }
            // The new call sign's own name and place should replace what is
            // here, even if it was typed; a nickname or notes typed for this
            // person still stand.
            typed = typed.filter { !$0.isFromRecord }
            if !keepsDetails { takeOutFilled() }
            lookup = .none
            return true
        }

        /// Fill in what a lookup found, replacing whatever the last one did.
        fileprivate mutating func fill(from entry: UserEntry) {
            takeOutFilled()
            keepsDetails = false
            put(CheckInBatch.values(of: entry))
            street = entry.street.meaningful ?? ""
        }

        /// What the cells QRZ answers for hold, to tell whether they change while
        /// it is being asked.
        fileprivate var recordCells: [Field: String] {
            Dictionary(uniqueKeysWithValues: Field.allCases.filter(\.isFromRecord).map { ($0, self[keyPath: $0.keyPath]) })
        }

        /// Lay QRZ's answer over the row. What QRZ doesn't have stays as it is, and
        /// so does what was typed; but when the operator asked for the answer, only
        /// what was typed since, going by what the cells held then.
        fileprivate mutating func fill(from record: HamRecord, over known: UserEntry?, asked cells: [Field: String]?) {
            if filledFor != normalizedCall { takeOutFilled() }      // about somebody else
            keepsDetails = false
            if let known { refill(from: known) }
            let row = self
            func isKept(_ field: Field) -> Bool {
                row.typed.contains(field) && (cells == nil || cells?[field] != row[keyPath: field.keyPath])
            }
            let keepsName = cells != nil && (isKept(.firstName) || isKept(.lastName))
            let answer = UserEntry(record: record)
            for (field, value) in CheckInBatch.values(of: answer) where !isKept(field) && !(field.isName && keepsName) {
                typed.remove(field)
                put([field: value])
                fromQRZ.insert(field)
            }
            if let newStreet = answer.street.meaningful { (street, hasQRZStreet) = (newStreet, true) }
        }

        /// Bring what was only copied from the directory up to date with it.
        fileprivate mutating func refill(from known: UserEntry) {
            let values = CheckInBatch.values(of: known), keepsName = hasOwnName
            for field in Field.allCases where !isOwn(field) && !(field.isName && keepsName) {
                self[keyPath: field.keyPath] = values[field] ?? ""
                filled[field] = values[field]
            }
            if !hasQRZStreet { street = known.street.meaningful ?? "" }
        }

        private mutating func put(_ values: [Field: String]) {
            for (field, value) in values where !typed.contains(field) {
                self[keyPath: field.keyPath] = value
                filled[field] = value
            }
            filledFor = normalizedCall
        }

        private mutating func takeOutFilled() {
            for (field, value) in filled where !typed.contains(field) && self[keyPath: field.keyPath] == value {
                self[keyPath: field.keyPath] = ""
            }
            filled = [:]
            fromQRZ = []
            (street, hasQRZStreet) = ("", false)
        }
    }

    /// The cells an entry has something for.
    private nonisolated static func values(of entry: UserEntry) -> [Field: String] {
        let name = entry.splitName
        let all: [Field: String] = [
            .firstName: name.first, .nickname: entry.nickname, .lastName: name.last,
            .city: entry.city, .county: entry.county, .state: entry.state, .notes: entry.notes,
        ]
        var values = all.compactMapValues(\.meaningful)
        // A name comes whole: half of it with half of another is nobody's.
        if values[.firstName] != nil || values[.lastName] != nil {
            for half in [Field.firstName, .lastName] where values[half] == nil { values[half] = "" }
        }
        return values
    }

    /// The outcome of asking QRZ about a call sign.
    enum QRZAnswer: Equatable {
        case found(HamRecord)
        case miss(String)
    }

    private(set) var rows: [Row] = [] {
        didSet { countRows() }
    }
    /// How many rows have anything in them, and how many of those can be
    /// submitted: the ones with a call sign. Kept, and only written when they
    /// change, so that a window showing a count isn't redrawn at every keystroke.
    private(set) var enteredCount = 0
    private(set) var waitingCount = 0
    /// The check-in being changed, when this is one row opened for editing.
    let editing: CheckIn.ID?

    private let directory: (String) -> UserEntry?
    private let qrz: (String) async -> QRZAnswer
    private let pause: Duration

    @ObservationIgnored private var lookups: [Row.ID: Task<Void, Never>] = [:]
    /// QRZ answers already received, so retyping or correcting a call sign
    /// doesn't ask twice.
    @ObservationIgnored private var found: [String: HamRecord] = [:]

    /// How many rows the spreadsheet shows before anything is typed.
    private static let minimumRows = 8

    /// `pause` is how long typing must stop before QRZ is asked: long enough
    /// not to look up every prefix of a call sign on the way to the whole of it.
    init(directory: @escaping (String) -> UserEntry?,
         qrz: @escaping (String) async -> QRZAnswer,
         editing row: (id: CheckIn.ID, row: Row)? = nil,
         pause: Duration = .milliseconds(600)) {
        self.directory = directory
        self.qrz = qrz
        self.pause = pause
        editing = row?.id
        if let row { rows = [row.row] }
        addBlankRows()
        countRows()         // didSet waits for init
    }

    // MARK: Reading

    /// The rows with anything in them.
    var entered: [Row] { rows.filter { !$0.isBlank } }

    /// The first row that has details but no call sign to file them under, as
    /// its number in the spreadsheet.
    var rowMissingCallSign: Int? {
        rows.firstIndex { !$0.isBlank && $0.normalizedCall.isEmpty }.map { $0 + 1 }
    }

    /// Rows whose call sign an earlier row already has.
    var repeats: Set<Row.ID> {
        var seen: Set<String> = []
        return Set(rows.filter { !$0.normalizedCall.isEmpty && !seen.insert($0.normalizedCall).inserted }.map(\.id))
    }

    // MARK: Typing

    func type(_ value: String, in field: Field, of id: Row.ID) {
        // A cell reports its text once more on being left. That isn't typing.
        guard let i = index(id), rows[i][keyPath: field.keyPath] != value else { return }
        rows[i].type(value, in: field)
        addBlankRows()
    }

    func typeCallSign(_ value: String, of id: Row.ID) {
        guard let i = index(id), rows[i].retypeCallSign(value) else { return }
        addBlankRows()
        lookups.removeValue(forKey: id)?.cancel()

        let call = rows[i].normalizedCall
        guard !call.isEmpty else { return }
        if fillFromDirectory(i) { return }
        guard Self.looksLikeCallSign(call) else { return }
        lookups[id] = Task { [pause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await askQRZ(about: call, for: id)
        }
    }

    /// Only one station receives the NTS form, so ticking one unticks the rest.
    func setReceivingStation(_ on: Bool, of id: Row.ID) {
        for i in rows.indices where rows[i].isReceivingStation != (on && rows[i].id == id) {
            rows[i].isReceivingStation.toggle()
        }
        addBlankRows()
    }

    func setAnnouncement(_ on: Bool, of id: Row.ID) {
        guard let i = index(id) else { return }
        rows[i].hasAnnouncement = on
        addBlankRows()
    }

    func remove(_ id: Row.ID) {
        lookups.removeValue(forKey: id)?.cancel()
        rows.removeAll { $0.id == id }
        addBlankRows()
    }

    func clear() {
        lookups.values.forEach { $0.cancel() }
        lookups = [:]
        rows = []
        addBlankRows()
    }

    // MARK: Looking up

    /// Ask QRZ again, even about a station the directory knows.
    func refreshFromQRZ(_ id: Row.ID) {
        guard let i = index(id), !rows[i].normalizedCall.isEmpty else { return }
        let call = rows[i].normalizedCall
        found[call] = nil
        lookups.removeValue(forKey: id)?.cancel()
        let cells = rows[i].recordCells
        lookups[id] = Task { await askQRZ(about: call, for: id, asked: cells) }
    }

    /// Bring what was filled in from the directory up to date, for a grid that
    /// was put away and is being shown again.
    func refillFromDirectory() {
        for i in rows.indices where rows[i].lookup == .local || rows[i].lookup == .qrz {
            if let entry = directory(rows[i].normalizedCall) { rows[i].refill(from: entry) }
        }
    }

    /// Wait until every row has had its lookup, starting any that are still
    /// waiting for a pause in the typing.
    func finishLookups() async {
        for i in rows.indices where rows[i].lookup == .none && !rows[i].normalizedCall.isEmpty {
            let id = rows[i].id, call = rows[i].normalizedCall
            lookups.removeValue(forKey: id)?.cancel()
            if fillFromDirectory(i) { continue }
            lookups[id] = Task { await askQRZ(about: call, for: id) }
        }
        await pendingLookups()
    }

    /// Wait for lookups already on their way, pauses included.
    func pendingLookups() async {
        for lookup in lookups.values { await lookup.value }
    }

    /// Fill a row from the operator directory. False when QRZ should be asked as
    /// well: the directory doesn't have the station, or has only a nickname or
    /// notes for it.
    private func fillFromDirectory(_ i: Int) -> Bool {
        guard let entry = directory(rows[i].normalizedCall) else { return false }
        rows[i].fill(from: entry)
        guard entry.hasStationDetails else { return false }
        rows[i].lookup = .local
        return true
    }

    /// `asked` is what the cells held when the operator asked for this, if they did.
    private func askQRZ(about call: String, for id: Row.ID, asked cells: [Field: String]? = nil) async {
        guard let i = index(id), rows[i].normalizedCall == call else { return }
        rows[i].lookup = .searching
        let answer: QRZAnswer
        if let known = found[call] { answer = .found(known) } else { answer = await qrz(call) }
        if case .found(let record) = answer { found[call] = record }

        // The row may have been removed, or its call sign retyped, meanwhile.
        guard let i = index(id), rows[i].normalizedCall == call, !Task.isCancelled else { return }
        switch answer {
        case .found(let record):
            rows[i].fill(from: record, over: directory(call), asked: cells)
            rows[i].lookup = .qrz
        case .miss(let why):
            rows[i].lookup = .notFound(why)
        }
    }

    /// Whether this could be a whole call sign: a prefix, a digit, and a suffix
    /// of letters, with an optional portable designator either side. Keeps
    /// half-typed ones from being sent to QRZ.
    static func looksLikeCallSign(_ call: String) -> Bool {
        call.wholeMatch(of: callSignPattern) != nil
    }
    /// Made once: it is compiled when first used, and asked at every keystroke.
    private static let callSignPattern =
        #/([A-Z0-9]{1,4}/)?([A-Z]{1,2}|[0-9][A-Z]{1,2})[0-9]{1,4}[A-Z]{1,4}(/[A-Z0-9]{1,4})?/#

    // MARK: Rows

    private func index(_ id: Row.ID) -> Int? { rows.firstIndex { $0.id == id } }

    private func countRows() {
        let entered = rows.count { !$0.isBlank }, waiting = rows.count { !$0.normalizedCall.isEmpty }
        if entered != enteredCount { enteredCount = entered }
        if waiting != waitingCount { waitingCount = waiting }
    }

    /// Always leave an empty row to type into, as a spreadsheet does.
    private func addBlankRows() {
        guard editing == nil else { return }
        while rows.count < Self.minimumRows || rows.last?.isBlank != true { rows.append(Row()) }
    }
}

extension UserEntry {
    /// The directory's view of a check-in.
    init(checkIn: CheckIn) {
        self.init(callSign: checkIn.callSign, name: checkIn.name,
                  firstName: checkIn.firstName, lastName: checkIn.lastName,
                  nickname: checkIn.nickname, city: checkIn.city, county: checkIn.county,
                  state: checkIn.state, notes: checkIn.notes)
    }
}
