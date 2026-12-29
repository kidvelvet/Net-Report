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

import AppKit
import SwiftUI

/// The check-in window. Page one is a spreadsheet to take call signs down in;
/// Break turns to page two, everyone taken down, to recognize them from and
/// correct before they are submitted to the net.
struct CheckInSheetView: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts
    let page: NetSession.CheckInPage

    private var isSummary: Bool { page == .summary }

    var body: some View {
        let batch = session.batch
        let count = batch.entered.count
        let size = fonts.cgSize(isSummary ? .breakSummary : .checkInSheet)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSummary ? "Break — \(count) station\(count == 1 ? "" : "s") to recognize" : "Add Check-ins")
                        .font(.title2.bold())
                    Text(isSummary
                         ? "Click anything to change it. Submit adds everyone to the net, logs the break, "
                           + "and brings up an empty spreadsheet for the next round."
                         : "Type a call sign and the rest fills in: from your directory, or QRZ.com when "
                           + "you pause. Tab moves across, Return moves down.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                FontSizeControl(box: isSummary ? .breakSummary : .checkInSheet)
            }

            CheckInGrid(batch: batch, onlyEntered: isSummary, size: size)
                .disabled(session.isSubmitting)
                // A different page is a different grid: focus starts afresh.
                .id(isSummary)

            HStack {
                if isSummary {
                    Button("Back") { session.presentAddCheckIn() }
                        .help("Go back to the spreadsheet to add more call signs")
                } else {
                    Button("Close") { session.closeCheckIns() }
                        .keyboardShortcut(.cancelAction)
                        .help("Close this window. What you have typed is kept for when you reopen it.")
                }
                Spacer()
                TrafficCounter()
                Spacer()
                if session.isSubmitting { ProgressView().controlSize(.small) }
                if isSummary {
                    Button("Submit and Close") { Task { await session.submitCheckIns(thenClose: true) } }
                        .help("Add everyone here to the net, log the break, and go back to the main screen")
                    Button("Submit") { Task { await session.submitCheckIns() } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Add everyone here to the net, log the break, and start the next round (⌘↩)")
                } else {
                    Button("Break") { session.takeBreak() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("b", modifiers: .command)
                        .help("Review everyone taken down so far, then submit them (⌘B)")
                }
            }
            .disabled(session.isSubmitting)
        }
        .padding(20)
        .frame(minWidth: GridWidths.window(for: size), minHeight: 420, idealHeight: 520)
    }
}

/// Change one check-in already in the net, in the same cells it was entered in.
struct EditCheckInView: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts
    let batch: CheckInBatch

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Edit Check-in").font(.title2.bold())
                Spacer()
                FontSizeControl(box: .checkInSheet)
            }
            CheckInGrid(batch: batch, onlyEntered: false, size: fonts.cgSize(.checkInSheet))
            HStack {
                Button("Cancel") { session.cancelEdit() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if session.isSubmitting { ProgressView().controlSize(.small) }
                Button("Save") { Task { await session.saveEdit() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .disabled(session.isSubmitting)
        .padding(20)
        .frame(minWidth: GridWidths.window(for: fonts.cgSize(.checkInSheet)), minHeight: 190, idealHeight: 200)
    }
}

// MARK: - Grid

/// The cells themselves: the same grid on every page, so correcting a call sign
/// on the summary fills in its row just as typing it did.
struct CheckInGrid: View {
    @Environment(NetSession.self) private var session
    let batch: CheckInBatch
    let onlyEntered: Bool
    let size: CGFloat
    /// False when adding to the directory, where nobody is checking in.
    var isForNet = true

    @FocusState private var focus: Cell?

    private struct Cell: Hashable {
        var row: CheckInBatch.Row.ID
        /// Nil for the call sign.
        var field: CheckInBatch.Field?
    }

    private var rows: [CheckInBatch.Row] { onlyEntered ? batch.entered : batch.rows }

    var body: some View {
        GeometryReader { space in
            let widths = GridWidths(total: space.size.width, size: size, hasTicks: isForNet)
            VStack(spacing: 0) {
                header(widths)
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { number, row in
                                line(row, number: number + 1, widths)
                                    .background(number.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                                    .id(row.id)
                            }
                        }
                    }
                    .onChange(of: focus) { if let focus { scroller.scrollTo(focus.row) } }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.downArrow) { move(1) }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .border(Color(nsColor: .gridColor))
        .onAppear {
            // Ready to type the next call sign. The summary is for reading, so
            // nothing is selected there until something is clicked.
            guard !onlyEntered else { return }
            let next = batch.editing == nil ? batch.rows.first(where: \.isBlank) : batch.rows.first
            focus = next.map { Cell(row: $0.id, field: nil) }
        }
    }

    // MARK: Header

    private func header(_ widths: GridWidths) -> some View {
        HStack(spacing: 0) {
            if isForNet {
                Text("NTS").frame(width: widths.nts)
                    .help("This station receives the NTS form. Only one can.")
                Text("Announcement").frame(width: widths.announcement)
                    .help("This station has an announcement or QST to read")
            }
            title("Call Sign", widths.callSign)
            ForEach(CheckInBatch.Field.allCases, id: \.self) { title($0.title, widths[$0]) }
            Color.clear.frame(width: widths.actions, height: 1)
        }
        .font(.system(size: max(size - 2, 9), weight: .semibold))
        .lineLimit(1)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .bottom) { Color(nsColor: .gridColor).frame(height: 1) }
    }

    private func title(_ text: String, _ width: CGFloat) -> some View {
        Text(text).padding(.leading, 6).frame(width: width, alignment: .leading)
    }

    // MARK: Rows

    private func line(_ row: CheckInBatch.Row, number: Int, _ widths: GridWidths) -> some View {
        HStack(spacing: 0) {
            if isForNet {
                tick("NTS", number, Binding(get: { row.isReceivingStation },
                                            set: { batch.setReceivingStation($0, of: row.id) }))
                    .frame(width: widths.nts)
                tick("Announcement", number, Binding(get: { row.hasAnnouncement },
                                                     set: { batch.setAnnouncement($0, of: row.id) }))
                    .frame(width: widths.announcement)
            }

            HStack(spacing: 2) {
                let isFocused = focus == Cell(row: row.id, field: nil)
                // Capitals only once it is left: rewriting the text during
                // typing would throw the insertion point to the end.
                TextField("", text: Binding(get: { isFocused ? row.callSign : row.normalizedCall },
                                            set: { batch.typeCallSign($0, of: row.id) }))
                    .font(.system(size: size, weight: .semibold, design: .monospaced))
                    .modifier(GridCellStyle(isFocused: isFocused, wraps: false))
                    .focused($focus, equals: Cell(row: row.id, field: nil))
                    .onSubmit { moveDown(from: row, in: nil) }
                    .accessibilityLabel("Call sign, row \(number)")
                status(row)
            }
            .padding(.trailing, 4)
            .cell(width: widths.callSign)

            ForEach(CheckInBatch.Field.allCases, id: \.self) { field in
                // The summary is read aloud from, so its cells wrap to show
                // everything; the entry page keeps to one line per station.
                TextField("", text: Binding(get: { row[keyPath: field.keyPath] },
                                            set: { batch.type($0, in: field, of: row.id) }),
                          axis: onlyEntered ? .vertical : .horizontal)
                    .font(.system(size: size))
                    .modifier(GridCellStyle(isFocused: focus == Cell(row: row.id, field: field), wraps: onlyEntered))
                    .focused($focus, equals: Cell(row: row.id, field: field))
                    .onSubmit { moveDown(from: row, in: field) }
                    .accessibilityLabel("\(field.title), row \(number)")
                    .cell(width: widths[field])
            }

            HStack(spacing: 6) {
                if !row.isBlank {
                    Button { batch.refreshFromQRZ(row.id) } label: { Image(systemName: "arrow.clockwise.icloud") }
                        .help("Look this call sign up on QRZ.com again. The nickname and notes are kept.")
                        .disabled(row.normalizedCall.isEmpty)
                    if batch.editing == nil {
                        Button { remove(row) } label: { Image(systemName: "minus.circle") }
                            .help("Remove this row")
                    }
                }
            }
            .buttonStyle(.borderless)
            .frame(width: widths.actions)
        }
        .frame(minHeight: size + 13)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) { Color(nsColor: .gridColor).frame(height: 1) }
    }

    private func tick(_ name: String, _ number: Int, _ isOn: Binding<Bool>) -> some View {
        Toggle("", isOn: isOn).toggleStyle(.checkbox).labelsHidden()
            .accessibilityLabel("\(name), row \(number)")
    }

    /// Where the row's details came from, and anything to watch out for.
    @ViewBuilder
    private func status(_ row: CheckInBatch.Row) -> some View {
        if batch.isRepeat(row) {
            icon("exclamationmark.triangle.fill", .orange, "Already in this list. Only the first is saved.")
        } else if isForNet, batch.editing == nil, session.isCheckedIn(row.normalizedCall) {
            icon("exclamationmark.triangle.fill", .orange, "Already checked in to this net.")
        } else {
            switch row.lookup {
            case .none, .logged:      EmptyView()
            case .searching:          ProgressView().controlSize(.mini)
            case .local:
                icon("internaldrive.fill", .green, isForNet ? "Filled in from your directory."
                     : "Already in your directory. Saving updates it.")
            case .qrz:                icon("antenna.radiowaves.left.and.right", .blue, "Filled in from QRZ.com.")
            case .notFound(let why):  icon("questionmark.circle.fill", .orange, why)
            }
        }
    }

    private func icon(_ name: String, _ color: Color, _ help: String) -> some View {
        Image(systemName: name).font(.system(size: max(size - 3, 9))).foregroundStyle(color)
            .help(help).accessibilityLabel(help)
    }

    /// Return moves down the column, except that from anywhere in an entry row
    /// it goes to the next call sign, which is what comes next on the air.
    private func moveDown(from row: CheckInBatch.Row, in field: CheckInBatch.Field?) {
        guard batch.editing == nil, let i = rows.firstIndex(where: { $0.id == row.id }),
              rows.indices.contains(i + 1) else { return }
        focus = Cell(row: rows[i + 1].id, field: onlyEntered ? field : nil)
    }

    /// Up and down arrows: the same column, one row over.
    private func move(_ step: Int) -> KeyPress.Result {
        guard let focus, let i = rows.firstIndex(where: { $0.id == focus.row }),
              rows.indices.contains(i + step) else { return .ignored }
        self.focus = Cell(row: rows[i + step].id, field: focus.field)
        return .handled
    }

    private func remove(_ row: CheckInBatch.Row) {
        // Focus must leave a row before it goes, or the end of that edit is
        // reported for a row that no longer exists.
        if focus?.row == row.id { focus = nil }
        batch.remove(row.id)
        if onlyEntered, batch.entered.isEmpty { session.presentAddCheckIn() }
    }
}

// MARK: - Layout

/// Column widths, shared by every grid of operators. The narrow columns are fixed for their text size; the rest of
/// the width is shared out, most of it to the notes.
struct GridWidths {
    let nts, announcement, callSign, actions: CGFloat
    private let fields: [CheckInBatch.Field: CGFloat]

    init(total: CGFloat, size: CGFloat, hasTicks: Bool) {
        let scale = size / 13
        nts = hasTicks ? 40 * scale : 0
        announcement = hasTicks ? 96 * scale : 0
        callSign = 108 * scale
        actions = 52
        let state = 48 * scale
        let shares: [CheckInBatch.Field: CGFloat] = [
            .firstName: 1.1, .nickname: 0.9, .lastName: 1.15, .city: 1.15, .county: 1.05, .notes: 2.2,
        ]
        let unit = max(total - nts - announcement - callSign - state - actions, 300) / shares.values.reduce(0, +)
        fields = shares.mapValues { ($0 * unit).rounded(.down) }.merging([.state: state]) { $1 }
    }

    subscript(_ field: CheckInBatch.Field) -> CGFloat { fields[field] ?? 0 }

    /// How wide the window should be for text of this size, within the screen.
    static func window(for size: CGFloat) -> CGFloat {
        let screen = NSScreen.main?.visibleFrame.width ?? 1280
        return min(1100 * max(size, 13) / 13, screen - 80)
    }
}

extension CheckInBatch.Field {
    var title: String {
        switch self {
        case .firstName: return "First Name"
        case .nickname:  return "Nickname"
        case .lastName:  return "Last Name"
        case .city:      return "City"
        case .county:    return "County"
        case .state:     return "State"
        case .notes:     return "Notes"
        }
    }
}

/// Plain text until it is clicked, then outlined as the active cell.
struct GridCellStyle: ViewModifier {
    let isFocused: Bool
    let wraps: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .lineLimit(wraps ? 1...6 : 1...1)
            .padding(.horizontal, 6)
            .padding(.vertical, wraps ? 5 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay { if isFocused { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) } }
    }
}

extension View {
    func cell(width: CGFloat) -> some View {
        frame(width: width)
            .overlay(alignment: .leading) { Color(nsColor: .gridColor).frame(width: 1) }
    }
}
