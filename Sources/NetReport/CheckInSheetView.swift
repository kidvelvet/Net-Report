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
        let count = batch.enteredCount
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

    fileprivate struct Cell: Hashable {
        var row: CheckInBatch.Row.ID
        /// Nil for the call sign.
        var field: CheckInBatch.Field?
    }

    private var rows: [CheckInBatch.Row] { onlyEntered ? batch.entered : batch.rows }

    var body: some View {
        GeometryReader { space in
            let widths = GridWidths(total: space.size.width, size: size, hasTicks: isForNet)
            let repeats = batch.repeats
            VStack(spacing: 0) {
                header(widths)
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { number, row in
                                CheckInLine(row: row, number: number + 1, isRepeat: repeats.contains(row.id),
                                            widths: widths, size: size, wraps: onlyEntered, isForNet: isForNet,
                                            focused: focus?.row == row.id ? focus : nil,
                                            batch: batch, focus: $focus, moveDown: moveDown, remove: remove)
                                    .equatable()
                                    .id(row.id)
                            }
                        }
                    }
                    .onChange(of: focus?.row) { _, row in if let row { scroller.scrollTo(row) } }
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

    // MARK: Moving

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
        if onlyEntered, batch.enteredCount == 0 { session.presentAddCheckIn() }
    }
}

/// One row. Compared before it is drawn again, so typing in one row or moving
/// between cells leaves the others alone: each has eight text fields in it.
private struct CheckInLine: View, Equatable {
    @Environment(NetSession.self) private var session
    let row: CheckInBatch.Row
    let number: Int
    /// An earlier row has this call sign.
    let isRepeat: Bool
    let widths: GridWidths
    let size: CGFloat
    let wraps: Bool
    let isForNet: Bool
    /// The active cell, when it is in this row.
    let focused: CheckInGrid.Cell?

    // The same for as long as the grid is up, so not compared. What these do
    // depends only on what they are given and on the batch as it is by then.
    let batch: CheckInBatch
    let focus: FocusState<CheckInGrid.Cell?>.Binding
    let moveDown: (CheckInBatch.Row, CheckInBatch.Field?) -> Void
    let remove: (CheckInBatch.Row) -> Void

    nonisolated static func == (a: CheckInLine, b: CheckInLine) -> Bool {
        a.row == b.row && a.number == b.number && a.isRepeat == b.isRepeat && a.focused == b.focused
            && a.size == b.size && a.widths == b.widths && a.wraps == b.wraps && a.isForNet == b.isForNet
    }

    var body: some View {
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
                let cell = CheckInGrid.Cell(row: row.id, field: nil), isFocused = focused == cell
                // Capitals only once it is left: rewriting the text during
                // typing would throw the insertion point to the end.
                GridCell(text: isFocused ? row.callSign : row.normalizedCall, label: "Call sign, row \(number)",
                         font: .system(size: size, weight: .semibold, design: .monospaced),
                         isFocused: isFocused, wraps: false, cell: cell, focus: focus,
                         type: { batch.typeCallSign($0, of: row.id) }, submit: { moveDown(row, nil) })
                    .equatable()
                status(row)
            }
            .padding(.trailing, 4)
            .frame(width: widths.callSign)

            ForEach(CheckInBatch.Field.allCases, id: \.self) { field in
                let cell = CheckInGrid.Cell(row: row.id, field: field)
                GridCell(text: row[keyPath: field.keyPath], label: "\(field.title), row \(number)",
                         font: .system(size: size), isFocused: focused == cell, wraps: wraps, cell: cell, focus: focus,
                         type: { batch.type($0, in: field, of: row.id) }, submit: { moveDown(row, field) })
                    .equatable()
                    .frame(width: widths[field])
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
        .overlay { GridLines(at: widths.lines) }
        .background(number.isMultiple(of: 2) ? Color.primary.opacity(0.03) : .clear)
    }

    private func tick(_ name: String, _ number: Int, _ isOn: Binding<Bool>) -> some View {
        Toggle("", isOn: isOn).toggleStyle(.checkbox).labelsHidden()
            .accessibilityLabel("\(name), row \(number)")
    }

    /// Where the row's details came from, and anything to watch out for.
    @ViewBuilder
    private func status(_ row: CheckInBatch.Row) -> some View {
        if isRepeat {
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
}

/// One cell of a row, likewise only drawn again when it changes.
private struct GridCell: View, Equatable {
    let text: String
    let label: String
    let font: Font
    let isFocused: Bool
    /// The summary is read aloud from, so its cells wrap to show everything;
    /// the entry page keeps to one line per station.
    let wraps: Bool
    let cell: CheckInGrid.Cell

    // These act on the cell's own row, whatever is in it, so aren't compared.
    let focus: FocusState<CheckInGrid.Cell?>.Binding
    let type: (String) -> Void
    let submit: () -> Void

    nonisolated static func == (a: GridCell, b: GridCell) -> Bool {
        a.text == b.text && a.label == b.label && a.font == b.font && a.isFocused == b.isFocused
            && a.wraps == b.wraps && a.cell == b.cell
    }

    var body: some View {
        TextField("", text: Binding(get: { text }, set: type), axis: wraps ? .vertical : .horizontal)
            .font(font)
            .modifier(GridCellStyle(isFocused: isFocused, wraps: wraps))
            .focused(focus, equals: cell)
            .onSubmit(submit)
            .accessibilityLabel(label)
    }
}

// MARK: - Layout

/// Column widths, shared by every grid of operators. The narrow columns are fixed for their text size; the rest of
/// the width is shared out, most of it to the notes.
struct GridWidths: Equatable {
    let nts, announcement, callSign, actions: CGFloat
    /// Where the call sign and each column after it begin.
    let lines: [CGFloat]
    private let fields: [CheckInBatch.Field: CGFloat]

    init(total: CGFloat, size: CGFloat, hasTicks: Bool) {
        // Whole points, so that the lines between the columns stay sharp.
        let scale = size / 13
        nts = hasTicks ? (40 * scale).rounded() : 0
        announcement = hasTicks ? (96 * scale).rounded() : 0
        callSign = (108 * scale).rounded()
        actions = 52
        let state = (48 * scale).rounded()
        let shares: [CheckInBatch.Field: CGFloat] = [
            .firstName: 1.1, .nickname: 0.9, .lastName: 1.15, .city: 1.15, .county: 1.05, .notes: 2.2,
        ]
        let unit = max(total - nts - announcement - callSign - state - actions, 300) / shares.values.reduce(0, +)
        let fields = shares.mapValues { ($0 * unit).rounded(.down) }.merging([.state: state]) { $1 }
        self.fields = fields

        var edge = nts + announcement
        var lines = [edge]
        for width in [callSign] + CheckInBatch.Field.allCases.dropLast().map({ fields[$0] ?? 0 }) {
            edge += width
            lines.append(edge)
        }
        self.lines = lines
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
            .padding(EdgeInsets(top: wraps ? 5 : 0, leading: 6, bottom: wraps ? 5 : 0, trailing: 6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay { if isFocused { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) } }
    }
}

/// The lines before each column of a row and beneath it, drawn as one shape:
/// a view for every line was most of what a row was made of.
struct GridLines: View {
    let columns: [CGFloat]
    init<S: Sequence>(at columns: S) where S.Element == CGFloat { self.columns = Array(columns) }

    var body: some View {
        Edges(columns: columns).fill(Color(nsColor: .gridColor)).allowsHitTesting(false)
    }

    private struct Edges: Shape {
        let columns: [CGFloat]
        func path(in row: CGRect) -> Path {
            Path { path in
                for x in columns { path.addRect(CGRect(x: x, y: 0, width: 1, height: row.height - 1)) }
                path.addRect(CGRect(x: 0, y: row.height - 1, width: row.width, height: 1))
            }
        }
    }
}
