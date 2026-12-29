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

/// Shown when the app opens, before anything else: carry on with the current
/// database, or use one kept somewhere else, such as a copy on a backup drive.
struct DatabaseChoiceView: View {
    @Environment(NetSession.self) private var session
    /// What is in each folder on offer. Looked up in the background, since one
    /// may be on a slow drive or share.
    @State private var contents: [URL: DataFolder.Contents] = [:]

    private var current: URL { session.outputDirectory.standardizedFileURL }
    private var others: [URL] { session.recentFolders.filter { $0.path != current.path } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Which database?").font(.largeTitle.bold())
                Text("Your operators and report log are kept together in one folder.")
                    .foregroundStyle(.secondary)
            }

            GroupBox("Current") { row(current, isCurrent: true).padding(6) }

            if !others.isEmpty {
                GroupBox("Used before") {
                    VStack(spacing: 8) {
                        ForEach(others, id: \.self) { folder in
                            row(folder, isCurrent: false)
                            if folder != others.last { Divider() }
                        }
                    }
                    .padding(6)
                }
            }

            HStack {
                Button("Choose Another Location…") { session.chooseDatabaseInteractive() }
                    .help("On this Mac, a backup drive, a synced folder, or a network share")
                Spacer()
                Button("Check Again", systemImage: "arrow.clockwise") { Task { await look() } }
                    .buttonStyle(.borderless)
                    .help("Look again, after connecting a drive")
            }
        }
        .frame(maxWidth: 620)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: session.recentFolders) { await look() }
    }

    private func look() async {
        // All at once, so that one slow share doesn't hold up the rest.
        await withTaskGroup(of: (URL, DataFolder.Contents).self) { group in
            for folder in [current] + others {
                group.addTask {
                    // Not on Swift's own threads: a share that hangs would keep one.
                    await withCheckedContinuation { found in
                        DispatchQueue.global(qos: .userInitiated).async {
                            found.resume(returning: (folder, DataFolder.inspect(folder)))
                        }
                    }
                }
            }
            for await (folder, found) in group { contents[folder] = found }
        }
    }

    private func row(_ folder: URL, isCurrent: Bool) -> some View {
        let found = contents[folder]
        return HStack(spacing: 12) {
            Image(systemName: icon(found)).font(.title2).foregroundStyle(isUsable(found) ? Color.accentColor : .orange)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.lastPathComponent).font(.headline)
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(folder.path)
                Text(describe(found)).font(.callout)
                    .foregroundStyle(isUsable(found) ? .primary : .secondary)
            }
            Spacer()
            if isCurrent {
                Button("Use This Database") { session.pickDatabase(at: folder) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isUsable(found))
            } else {
                Button("Use") { session.pickDatabase(at: folder) }
                    .disabled(!isUsable(found))
            }
        }
    }

    private func isUsable(_ contents: DataFolder.Contents?) -> Bool {
        switch contents {
        case .databases, .backups, .empty: return true
        case .unavailable, .readOnly, nil: return false
        }
    }

    private func icon(_ contents: DataFolder.Contents?) -> String {
        switch contents {
        case .databases, nil:         return "externaldrive.fill"
        case .backups, .empty:        return "externaldrive.badge.plus"
        case .readOnly:               return "lock.fill"
        case .unavailable:            return "externaldrive.badge.questionmark"
        }
    }

    private func describe(_ contents: DataFolder.Contents?) -> String {
        switch contents {
        case nil:          return "Looking…"
        case .unavailable: return "Not found. If it is on another drive or a share, connect it."
        case .readOnly:    return "Nothing can be saved here."
        case .empty:       return "No database here yet."
        case .backups:     return "Backup copies only. Using it sets up a database from them."
        case .databases(let summary):
            var parts = [count(summary.operators, "operator"), count(summary.reports, "net report")]
            if let date = summary.lastChanged {
                parts.append("changed \(date.formatted(date: .abbreviated, time: .shortened))")
            }
            return parts.joined(separator: " · ")
        }
    }

    private func count(_ number: Int?, _ noun: String) -> String {
        guard let number else { return "\(noun)s can't be read" }
        return "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}
