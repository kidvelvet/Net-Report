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

/// The fully-resolved field values printed on the ARRL radiogram / NTS form.
/// Computed once and consumed by both the on-screen summary and the PDF drawer,
/// mirroring the `nts_data` dictionary the Python assembled.
public struct NTSForm: Sendable, Equatable {
    public var messageNumber: String
    public var precedence: String
    public var handling: String          // HX code
    public var check: String
    public var fromCall: String
    public var placeOrigin: String
    public var timeFiled: String
    public var dateFiled: String
    public var toStation: String
    public var toName: String
    public var toStreet: String
    public var toCityState: String
    public var line1: String
    public var line2: String

    public init(
        messageNumber: String,
        precedence: String = "Routine",
        handling: String = "HXG",
        check: String = "10",
        fromCall: String,
        placeOrigin: String,
        timeFiled: String,
        dateFiled: String,
        toStation: String,
        toName: String,
        toStreet: String,
        toCityState: String,
        line1: String,
        line2: String
    ) {
        self.messageNumber = messageNumber
        self.precedence = precedence
        self.handling = handling
        self.check = check
        self.fromCall = fromCall
        self.placeOrigin = placeOrigin
        self.timeFiled = timeFiled
        self.dateFiled = dateFiled
        self.toStation = toStation
        self.toName = toName
        self.toStreet = toStreet
        self.toCityState = toCityState
        self.line1 = line1
        self.line2 = line2
    }

    /// A compact textual rendering for the on-screen NTS summary, matching the
    /// lines the Python CLI printed before saving.
    public var summaryText: String {
        """
        Message Number: \(messageNumber) | \(precedence) | \(handling) | \(fromCall) | \(check) | \(placeOrigin) | \(dateFiled)
        TO: \(toStation)
        Line 1: \(line1)
        Line 2: \(line2)
        From: \(fromCall)
        """
    }
}

/// Outcome of generating a net report. The check-in list and the radiogram are
/// written as two separate, never-overwritten PDFs.
public struct NetReportResult: Sendable {
    public let nts: NTSForm
    public let checkinListURL: URL
    public let netReportURL: URL
    public let messageNumber: Int
    public let totalCheckins: Int
    public let message: String
    /// Where the PDFs of the report this one corrected are now, when it
    /// replaced one.
    public let backups: [URL]
}

/// Orchestrates a complete net report: assembles the NTS form, renders the PDF,
/// and appends the message-index row. This is the Swift equivalent of the tail
/// end of `ham_lookup.py`'s `main()`.
public enum NetReportBuilder {

    /// Build the NTS form values from the net inputs.
    ///
    /// `receivingNickname` replaces the receiving operator's given name on the
    /// form — e.g. W1AW "Theodore Marks" with nickname "Ted" prints as
    /// "Ted Marks".
    public static func makeNTSForm(
        messageNumber: Int,
        userCallSign: String,
        userRecord: HamRecord?,
        receivingStation: String,
        receivingRecord: HamRecord?,
        receivingNickname: String = "",
        totalCheckins: Int,
        trafficMessages: Int,
        date: Date = Date()
    ) -> NTSForm {
        let cal = Calendar(identifier: .gregorian)
        let day = cal.component(.day, from: date)

        let monthName = monthFormatter.string(from: date)
        let timeFiled = timeFormatter.string(from: date)

        let userCity = userRecord?.city ?? "Unknown"
        let userState = userRecord?.state ?? "Unknown"

        let line1 = "Oregon D1 Net Report \(monthName)"
        let line2 = "\(day) checkins \(totalCheckins) traffic \(trafficMessages)"

        let toName: String
        let toStreet: String
        let toCityState: String
        let nickname = receivingNickname.trimmingCharacters(in: .whitespaces)
        if let r = receivingRecord {
            toName = "\(r.callSign) - \(r.displayName(nickname: nickname))"
            toStreet = r.street
            toCityState = "\(r.city), \(r.state)"
        } else {
            // No QRZ record: still honour a nickname the operator typed.
            toName = nickname.isEmpty ? receivingStation : "\(receivingStation) - \(nickname)"
            toStreet = "Unknown"
            toCityState = "Unknown"
        }

        return NTSForm(
            messageNumber: String(messageNumber),
            fromCall: userCallSign,
            placeOrigin: "\(userCity), \(userState)",
            timeFiled: timeFiled,
            dateFiled: "\(monthName) \(day)",
            toStation: receivingStation,
            toName: toName,
            toStreet: toStreet,
            toCityState: toCityState,
            line1: line1,
            line2: line2
        )
    }

    /// Subfolder names (under the output directory) for each PDF kind.
    public static let checkinListFolder = "Checkin List"
    public static let netReportsFolder = "Net Reports"

    // Formatters are built once and reused: DateFormatter is expensive to
    // create, and these run on every report and filename.
    private static let monthFormatter = posixFormatter("MMMM")
    private static let timeFormatter = posixFormatter("HHmm")
    private static let fileTokenFormatter = posixFormatter("yyyyMMdd_HHmmss")

    private static func posixFormatter(_ format: String) -> DateFormatter {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = format
        return fmt
    }

    /// Date+time token used in filenames so reports are never overwritten,
    /// e.g. `20260221_200027`.
    public static func timestampToken(for date: Date = Date()) -> String {
        fileTokenFormatter.string(from: date)
    }

    public static func checkinListFilename(for date: Date = Date()) -> String {
        "checkin_list_\(timestampToken(for: date)).pdf"
    }

    public static func netReportFilename(for date: Date = Date()) -> String {
        "net_report_\(timestampToken(for: date)).pdf"
    }

    /// Generate the report into `outputDirectory`, writing two never-overwritten
    /// PDFs — the check-in list (in `Checkin List/`) and the radiogram net report
    /// (in `Net Reports/`) — and logging a row in the database. Returns the
    /// resolved NTS form and both paths.
    ///
    /// `replacing` is an earlier report of the same net to correct: its message
    /// number is kept and its row updated, rather than logging a second one. Its
    /// PDFs are kept too, renamed as backups.
    public static func generate(
        userCallSign: String,
        userRecord: HamRecord?,
        receivingStation: String,
        receivingRecord: HamRecord?,
        receivingNickname: String = "",
        checkIns: [CheckIn],
        trafficMessages: Int,
        outputDirectory: URL,
        checkinListDirectory: URL? = nil,
        netReportsDirectory: URL? = nil,
        database: NetDatabase,
        replacing earlier: NetReportResult? = nil,
        date: Date = Date()
    ) throws -> NetReportResult {
        let fm = FileManager.default
        // Each kind of PDF can be sent somewhere of the operator's choosing;
        // without an override they sit in their usual subfolder of the data
        // folder.
        let checkinDir = checkinListDirectory
            ?? outputDirectory.appendingPathComponent(checkinListFolder, isDirectory: true)
        let netReportDir = netReportsDirectory
            ?? outputDirectory.appendingPathComponent(netReportsFolder, isDirectory: true)
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: checkinDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: netReportDir, withIntermediateDirectories: true)

        let logged = earlier.flatMap { report in
            database.reportID(messageNumber: report.messageNumber, pdfPath: report.netReportURL.path)
                .map { (id: $0, number: report.messageNumber) }
        }
        let messageNumber = logged?.number ?? database.nextMessageNumber()
        let total = checkIns.count

        let nts = makeNTSForm(
            messageNumber: messageNumber,
            userCallSign: userCallSign,
            userRecord: userRecord,
            receivingStation: receivingStation,
            receivingRecord: receivingRecord,
            receivingNickname: receivingNickname,
            totalCheckins: total,
            trafficMessages: trafficMessages,
            date: date
        )

        let header = ["Call Sign", "Name", "Nickname", "City", "County", "Notes"]
        let rows = [header] + checkIns.map(\.tableRow)
        // The writers report where each file actually went: never over an
        // existing file, so a taken name gets a numbered sibling instead.
        let checkinURL = try RadiogramPDF.writeCheckinList(
            to: checkinDir.appendingPathComponent(checkinListFilename(for: date)),
            tableRows: rows, generatedAt: date)
        let netReportURL = try RadiogramPDF.writeNetReport(
            to: netReportDir.appendingPathComponent(netReportFilename(for: date)),
            nts: nts, generatedAt: date)

        // Log the net report (radiogram) as the recorded artifact, matching the
        // single pdf_file column the original CSV used.
        if let logged {
            try database.updateReport(
                id: logged.id,
                userCallSign: userCallSign,
                receivingStation: receivingStation,
                checkins: total,
                trafficMessages: trafficMessages,
                pdfPath: netReportURL.path,
                timestamp: date
            )
        } else {
            try database.appendReport(
                messageNumber: messageNumber,
                userCallSign: userCallSign,
                receivingStation: receivingStation,
                checkins: total,
                trafficMessages: trafficMessages,
                pdfPath: netReportURL.path,
                timestamp: date
            )
        }

        // If an original had already gone, the new file may have taken its very
        // name; that one is the report, not something to set aside.
        let superseded = (logged == nil ? [] : [earlier?.checkinListURL, earlier?.netReportURL])
            .compactMap { $0 }.filter { $0 != checkinURL && $0 != netReportURL }

        return NetReportResult(
            nts: nts,
            checkinListURL: checkinURL,
            netReportURL: netReportURL,
            messageNumber: messageNumber,
            totalCheckins: total,
            message: "Saved check-in list and net report.",
            // Last of all, so the originals keep their names if anything above
            // fails. Not a correction, no backup: a new message leaves the
            // earlier report standing in its own right.
            backups: superseded.compactMap(setAsideAsBackup)
        )
    }

    /// Rename a superseded PDF to `…_backup.pdf` beside the original. Nil when
    /// that can't be done — it was moved or deleted, say — in which case whatever
    /// is there is left alone. Never replaces another file.
    static func setAsideAsBackup(_ url: URL) -> URL? {
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        for attempt in 1...100 {
            let backup = folder
                .appendingPathComponent("\(stem)_backup" + (attempt == 1 ? "" : "-\(attempt)"))
                .appendingPathExtension(url.pathExtension)
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                return backup
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }
}
