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

import NetReportKit
import SwiftUI

/// The operator directory as a spreadsheet: click any cell and type. Each is
/// saved when it is left.
struct OperatorGrid: View {
    @Environment(NetSession.self) private var session
    let operators: [UserEntry]
    let size: CGFloat
    let onEdit: (UserEntry) -> Void
    let onDelete: (UserEntry) -> Void

    @FocusState private var focus: Cell?
    /// Counts presses of Return. A text field holds on to the action it was
    /// first given for that, so it only says so here, where the list is current.
    @State private var returns = 0
    /// The call sign being looked up again, and what came of the last one.
    @State private var refreshing: String?
    @State private var problem: String?

    typealias Cell = NetSession.DirectoryCell

    var body: some View {
        VStack(spacing: 0) {
            if let problem = session.operatorEditProblem ?? problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            GeometryReader { space in
                let widths = GridWidths(total: space.size.width, size: size, hasTicks: false)
                VStack(spacing: 0) {
                    header(widths)
                    ScrollViewReader { scroller in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(operators.enumerated()), id: \.element.id) { number, entry in
                                    OperatorLine(entry: entry, isShaded: !number.isMultiple(of: 2), widths: widths, size: size,
                                                 focused: focus?.call == entry.callSign ? focus : nil,
                                                 isRefreshing: refreshing == entry.callSign, canRefresh: refreshing == nil,
                                                 focus: $focus, submit: { returns += 1 }, refresh: refresh,
                                                 onEdit: onEdit, onDelete: onDelete)
                                        .equatable()
                                }
                            }
                        }
                        .onKeyPress(.upArrow) { move(-1, scroller) }
                        .onKeyPress(.downArrow) { move(1, scroller) }
                        .onChange(of: returns) { _ = move(1, scroller) }
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .onChange(of: focus) { session.commitOperatorEdits() }
        .onDisappear { session.commitOperatorEdits() }
    }

    private func header(_ widths: GridWidths) -> some View {
        HStack(spacing: 0) {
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

    private func move(_ step: Int, _ scroller: ScrollViewProxy) -> KeyPress.Result {
        guard let focus, let i = operators.firstIndex(where: { $0.callSign == focus.call }),
              operators.indices.contains(i + step) else { return .ignored }
        let next = Cell(call: operators[i + step].callSign, field: focus.field)
        self.focus = next
        // A row out of sight doesn't exist, so can't take the focus, until it is
        // scrolled to.
        scroller.scrollTo(next.call)
        return .handled
    }

    private func refresh(_ call: String) {
        focus = nil
        refreshing = call
        Task {
            problem = await session.refreshOperator(call)
            refreshing = nil
        }
    }
}

/// One operator. Compared before it is drawn again, as a check-in's row is.
private struct OperatorLine: View, Equatable {
    let entry: UserEntry
    let isShaded: Bool
    let widths: GridWidths
    let size: CGFloat
    /// The active cell, when it is in this row.
    let focused: OperatorGrid.Cell?
    let isRefreshing: Bool
    let canRefresh: Bool

    // Not compared, so these mustn't depend on what is in the list: a row that
    // hasn't changed keeps the ones it was first given.
    let focus: FocusState<OperatorGrid.Cell?>.Binding
    let submit: () -> Void
    let refresh: (String) -> Void
    let onEdit: (UserEntry) -> Void
    let onDelete: (UserEntry) -> Void

    nonisolated static func == (a: OperatorLine, b: OperatorLine) -> Bool {
        a.entry == b.entry && a.isShaded == b.isShaded && a.widths == b.widths && a.size == b.size
            && a.focused == b.focused && a.isRefreshing == b.isRefreshing && a.canRefresh == b.canRefresh
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(entry.callSign)
                .font(.system(size: size, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .padding(.horizontal, 6)
                .frame(width: widths.callSign, alignment: .leading)
                .help("Changed \(entry.updatedAt). A call sign can't be changed here: delete it and add the right one.")
            ForEach(CheckInBatch.Field.allCases, id: \.self) { field in
                let cell = OperatorGrid.Cell(call: entry.callSign, field: field)
                OperatorCell(entry: entry, field: field, size: size, isFocused: focused == cell)
                    .focused(focus, equals: cell)
                    .onSubmit(submit)
                    .frame(width: widths[field])
            }
            HStack(spacing: 6) {
                if isRefreshing {
                    ProgressView().controlSize(.mini).frame(width: 18)
                } else {
                    Button { refresh(entry.callSign) } label: { Image(systemName: "arrow.clockwise.icloud") }
                        .help("Fill in from QRZ.com. The nickname and notes are kept.")
                        .disabled(!canRefresh)
                }
                Button { focus.wrappedValue = nil; onDelete(entry) } label: { Image(systemName: "minus.circle") }
                    .help("Delete from the directory…")
            }
            .buttonStyle(.borderless)
            .frame(width: widths.actions)
        }
        .frame(minHeight: size + 13)
        .fixedSize(horizontal: false, vertical: true)
        // The call sign can't be edited, so isn't drawn as a cell.
        .overlay { GridLines(at: widths.lines.dropFirst()) }
        .background(isShaded ? Color.primary.opacity(0.03) : .clear)
        .contextMenu {
            Button("Edit All Details…") { focus.wrappedValue = nil; onEdit(entry) }
            Divider()
            Button("Delete…", role: .destructive) { focus.wrappedValue = nil; onDelete(entry) }
        }
    }
}

/// One cell. What is typed stays here, and with the session for saving, until
/// the cell is left.
private struct OperatorCell: View {
    @Environment(NetSession.self) private var session
    let entry: UserEntry
    let field: CheckInBatch.Field
    let size: CGFloat
    let isFocused: Bool
    @State private var draft: String?

    private var saved: String {
        switch field {
        case .firstName: return entry.splitName.first
        case .lastName:  return entry.splitName.last
        default:         return entry[keyPath: field.entryKeyPath]
        }
    }

    private var cell: OperatorGrid.Cell { OperatorGrid.Cell(call: entry.callSign, field: field) }

    /// What is being typed; or was, if it hasn't been saved; or what is saved.
    private var shown: String { (isFocused ? draft : nil) ?? session.heldText(in: cell) ?? saved }

    var body: some View {
        TextField("", text: Binding(get: { shown }, set: { text in
            guard text != shown else { return }
            draft = text
            session.holdOperatorEdit(text, in: cell)
            // The field reports its text once more as editing ends, which can
            // be after it has lost focus.
            if !isFocused { session.commitOperatorEdits() }
        }))
        .font(.system(size: size))
        .modifier(GridCellStyle(isFocused: isFocused, wraps: false))
        .accessibilityLabel("\(field.title), \(entry.callSign)")
        .onChange(of: isFocused) { draft = nil }
    }
}

/// Add operators heard on a net somebody else is running, or at any other time.
/// The same grid as check-ins are taken in, but saved to the directory only.
struct AddOperatorsView: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts
    @State private var problem: String?
    @State private var savedCount = 0

    var body: some View {
        let size = fonts.cgSize(.checkInSheet)
        let count = session.additions.waitingCount

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Operators").font(.title2.bold())
                    Text("Type a call sign and the rest fills in. Someone already in the directory is updated, "
                         + "so this is a quick way to add a note as well. No net is needed, and nobody is checked in.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                FontSizeControl(box: .checkInSheet)
            }
            CheckInGrid(batch: session.additions, onlyEntered: false, size: size, isForNet: false)
                .disabled(session.isSubmitting)
                .id(savedCount)     // after saving, start again at the first row
            HStack {
                Button("Close") { session.isAddingOperators = false }
                    .keyboardShortcut(.cancelAction)
                    .help("Close this window. What you have typed is kept for when you reopen it.")
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Spacer()
                if session.isSubmitting { ProgressView().controlSize(.small) }
                Button(count > 1 ? "Save \(count) to Directory" : "Save to Directory") {
                    Task {
                        problem = await session.saveAdditions()
                        if problem == nil { savedCount += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(session.isSubmitting || session.additions.enteredCount == 0)
                .help("Save everyone here, and leave the grid empty for more (⌘↩)")
            }
        }
        .padding(20)
        .frame(minWidth: GridWidths.window(for: size) - 60, minHeight: 420, idealHeight: 520)
        .onAppear { session.additions.refillFromDirectory() }
    }
}
