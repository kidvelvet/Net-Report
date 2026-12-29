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

import SwiftUI
import NetReportKit

/// Standalone window for managing both databases: browse and edit the operator
/// directory, review the report log, and back up or erase either one.
struct DatabaseManagerView: View {
    @Environment(NetSession.self) private var session
    @Environment(FontSettings.self) private var fonts

    @State private var kind: NetSession.DatabaseKind = .operators
    @State private var search = ""
    @State private var operators: [UserEntry] = []
    @State private var reports: [ReportRecord] = []
    @State private var reportSelection: Set<Int64> = []
    @State private var editingOperator: NetSession.OperatorDraft?
    @State private var pendingOperatorDelete: String?
    @State private var pendingReportDelete: ReportRecord?

    var body: some View {
        @Bindable var session = session
        // Once: searching the whole directory is the slow part of each keystroke.
        let shown = kind == .operators ? shownOperators : []

        VStack(spacing: 0) {
            Picker("Database", selection: $kind) {
                ForEach(NetSession.DatabaseKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider()

            if session.needsDatabaseChoice {
                ContentUnavailableView("No Database Open", systemImage: "externaldrive",
                                       description: Text("Choose one in the Net Report window first."))
                    .frame(maxHeight: .infinity)
            } else {
                switch kind {
                case .operators: operatorDirectory(shown)
                case .reports:   reportTable
                }

                Divider()
                footer(shown.count)
            }
        }
        .frame(minWidth: 900, idealWidth: 1140, minHeight: 420, idealHeight: 560)
        .sheet(isPresented: $session.isAddingOperators) { AddOperatorsView() }
        .onAppear(perform: reload)
        .onChange(of: kind) { _, _ in reload() }
        .onChange(of: session.databaseRevision) { _, _ in reload() }
        .sheet(item: $editingOperator) { draft in
            OperatorEditorView(draft: draft) { draft in
                guard session.saveOperator(draft) else {
                    // Said in the editor, which stays open with what was typed.
                    defer { session.errorMessage = nil }
                    return session.errorMessage
                }
                editingOperator = nil
                return nil
            } onCancel: {
                editingOperator = nil
            }
        }
        .confirmationDialog(
            pendingOperatorDelete.map { "Delete \($0) from the operator directory?" } ?? "",
            isPresented: Binding(get: { pendingOperatorDelete != nil },
                                 set: { if !$0 { pendingOperatorDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let call = pendingOperatorDelete {
                    session.deleteOperator(callSign: call)
                    operators.removeAll { $0.callSign == call }
                }
                pendingOperatorDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingOperatorDelete = nil }
        } message: {
            Text("This removes their saved nickname and notes. It does not "
                 + "affect tonight's check-in list.")
        }
        .confirmationDialog(
            pendingReportDelete.map { "Delete report #\($0.messageNumber)?" } ?? "",
            isPresented: Binding(get: { pendingReportDelete != nil },
                                 set: { if !$0 { pendingReportDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let row = pendingReportDelete {
                    session.deleteReport(id: row.id)
                    reportSelection.remove(row.id)
                    reports.removeAll { $0.id == row.id }
                }
                pendingReportDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingReportDelete = nil }
        } message: {
            Text("The generated PDF files are not deleted — only this log entry.")
        }
    }

    // MARK: - Tables

    private func operatorDirectory(_ shown: [UserEntry]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button("Add Operators…", systemImage: "plus") { session.isAddingOperators = true }
                    .buttonStyle(.borderedProminent)
                    .help("Add people you hear, without running a net (⇧⌘K)")
                Text("Click any cell to change it. Each is saved as you leave it.")
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("Search", text: $search, prompt: Text("Search names, places, notes"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                FontSizeControl(box: .operatorDirectory)
            }
            .padding(12)
            OperatorGrid(operators: shown, size: fonts.cgSize(.operatorDirectory),
                         // Read again: the row may have just been typed in.
                         onEdit: { editingOperator = session.operatorToEdit($0.callSign) },
                         onDelete: { pendingOperatorDelete = $0.callSign })
                .overlay {
                    if operators.isEmpty {
                        ContentUnavailableView("No Operators Yet", systemImage: "person.2",
                                               description: Text("Add Operators, or take check-ins on a net."))
                    } else if shown.isEmpty {
                        ContentUnavailableView.search(text: search)
                    }
                }
        }
    }

    private var shownOperators: [UserEntry] {
        let words = search.split(separator: " ")
        guard !words.isEmpty else { return operators }
        return operators.filter { entry in
            let text = [entry.callSign, entry.name, entry.firstName, entry.lastName, entry.nickname,
                        entry.city, entry.county, entry.state, entry.notes].joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    private var reportTable: some View {
        Table(reports, selection: $reportSelection) {
            TableColumn("#") { Text(String($0.messageNumber)).monospacedDigit() }
                .width(min: 34, ideal: 40)
            TableColumn("Date", value: \.timestamp).width(min: 130, ideal: 150)
            TableColumn("From", value: \.userCallSign).width(min: 70, ideal: 80)
            TableColumn("To", value: \.receivingStation).width(min: 70, ideal: 80)
            TableColumn("Check-ins") { Text(String($0.checkins)).monospacedDigit() }
                .width(min: 60, ideal: 70)
            TableColumn("Traffic") { Text(String($0.trafficMessages)).monospacedDigit() }
                .width(min: 50, ideal: 60)
            TableColumn("PDF", value: \.pdfFile)
        }
        .contextMenu(forSelectionType: ReportRecord.ID.self) { ids in
            if ids.count == 1, let id = ids.first,
               let row = reports.first(where: { $0.id == id }) {
                Button("Reveal PDF in Finder") { revealPDF(row) }
                Divider()
                Button("Delete…", role: .destructive) { pendingReportDelete = row }
            }
        }
    }

    // MARK: - Footer

    private func footer(_ shownCount: Int) -> some View {
        HStack {
            Text(countLabel(shownCount)).foregroundStyle(.secondary).font(.callout)
            Spacer()
            Button("Back Up…") { session.backupDatabase(kind) }
            Button("Erase All…", role: .destructive) {
                session.confirmAndErase(kind)
                reload()
            }
        }
        .padding(12)
    }

    private func countLabel(_ shownCount: Int) -> String {
        switch kind {
        case .operators:
            return (shownCount < operators.count ? "\(shownCount) of " : "")
                + "\(operators.count) operator\(operators.count == 1 ? "" : "s") · \(kind.fileName)"
        case .reports:
            return "\(reports.count) report\(reports.count == 1 ? "" : "s") · \(kind.fileName)"
        }
    }

    /// Load only the table on screen — reading both meant querying (and holding)
    /// the whole of the other database for nothing.
    private func reload() {
        switch kind {
        case .operators: operators = session.operatorRows()
        case .reports:   reports = session.reportRows()
        }
    }

    private func revealPDF(_ row: ReportRecord) {
        let url = URL(fileURLWithPath: row.pdfFile)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            session.errorMessage = "That PDF is no longer at \(row.pdfFile)."
        }
    }
}

// MARK: - Operator editor

/// Edit one saved operator's directory entry.
private struct OperatorEditorView: View {
    @Environment(NetSession.self) private var session
    @State var draft: NetSession.OperatorDraft
    /// Returns what went wrong, if it couldn't be saved.
    let onSave: (NetSession.OperatorDraft) -> String?
    let onCancel: () -> Void
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit \(draft.id)").font(.title2.bold())

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("First name")
                    TextField("First name", text: $draft.entry.firstName).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Last name")
                    TextField("Last name", text: $draft.entry.lastName).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Nickname")
                    TextField("optional", text: $draft.entry.nickname).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Street")
                    TextField("Street", text: $draft.entry.street).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("City")
                    TextField("City", text: $draft.entry.city).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("County")
                    TextField("County", text: $draft.entry.county).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("State")
                    TextField("State", text: $draft.entry.state)
                        .textFieldStyle(.roundedBorder).frame(width: 90)
                }
                GridRow(alignment: .top) {
                    Text("Notes")
                    TextEditor(text: $draft.entry.notes)
                        .font(.body)
                        .frame(height: 60)
                        .overlay(RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.secondary.opacity(0.4)))
                }
            }

            Text("The call sign identifies this entry and can't be changed here — "
                 + "delete and re-add to correct it.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Cancel") { onCancel() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    problem = onSave(draft)
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onChange(of: draft, initial: true) { session.operatorDraft = draft }
        .onDisappear { session.operatorDraft = nil }
    }
}
