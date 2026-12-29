# Net Report

A native SwiftUI macOS app (Apple Silicon, macOS 14+) for running a local
amateur-radio net. It is a redevelopment of the original Python `ham_lookup.py`
CLI, with the interactive prompt loop replaced by a real macOS interface.

## Features (ported from the Python tool)

- **QRZ XML lookups** — signs in to the QRZ XML data service with **your own
  account** and resolves call signs to name / street / city / county / state,
  with transparent re-login on session timeout. Credentials can be saved to the
  macOS **Keychain** so you only enter them once.
- **Receiving-station nickname** — the operator receiving the NTS form can be
  shown by a familiar name: W1AW "Theodore Marks" with nickname `Ted` prints as
  **"Ted Marks"** on the radiogram.
- **Check-in spreadsheet** — **Add Check-ins…** (⌘K) opens a grid with a row per
  station: NTS and Announcement checkboxes, then call sign, first name, nickname,
  last name, city, county, state, and notes. Typing a call sign fills in the rest
  of its row, at once from your directory, or from QRZ when you pause. Anything
  you type yourself is left alone.
- **Break summary** — **Break** (⌘B) turns to a second page showing everyone taken
  down since the last one, in larger type, so net control can recognize them.
  Click anything to correct it; changing a call sign fills in the right operator.
  **Submit** (⌘↩) adds them to the net, logs the break, and brings up an empty
  spreadsheet for the next round; **Submit and Close** goes back to the main
  screen. Nobody joins the net before that, and closing the window keeps what was
  typed.
- **Traffic counter** — count traffic on the main screen as it is passed.
  **Close Net…** asks how many additional pieces were passed, starting from that
  count, before anything is printed. The net report itself is one, so with nothing
  else passed the NTS form shows 1, and with two more it shows 3.
- **Corrections** — the operator is seeded as the first check-in. **Right-click
  any row** in the check-in list to **Edit** it in the same cells, or **Delete**
  it; double-click also opens it.
- **Notes** — one notes field per station. It is saved in the operator directory
  and filled in again next time, and appears in the **Activity log**, the check-in
  table, the Announcements window, and the **check-in list PDF**.
- **NTS checkbox** — tick it on any check-in and that operator (only one can be)
  becomes the station receiving the NTS form; their call sign and nickname fill
  the report automatically.
- **Close the net first** — the red close button quits the app, as **Quit** does.
  If the net hasn't been closed, or has changed since, both ask first, and so does
  **New Net**. **Close Net First** is the same as **Close Net…**: it saves the NTS
  form and the check-in list and uses the next message number, and then quits or
  starts the new net. **Quit** or **Start Without Saving** keeps neither and leaves
  the message number for next time. Details already saved in the operator
  directory stay there either way.
- **Announcements** — tick **Announcement** on a row to flag a
  station with an announcement or QST. Flagged rows get a 📣 marker in the
  check-in table and a `★ ANNOUNCEMENT` marker in the activity log, and
  **File ▸ Announcements** (⇧⌘A) opens a window collecting every flagged station
  with their notes, ready to read off. Each announcement has a **Read** checkbox:
  tick it once you've read it on the air and the entry dims and strikes through,
  the header shows "*n* of *m* read", and the button badge counts down to zero.
- **Force a QRZ refresh** — when a locally-cached record is missing details, the
  cloud button at the end of its row forces a fresh QRZ lookup and fills the gaps.
  Your **nickname and notes are never overwritten**.
- **Choice of database** — the app opens on the current database, with where it
  is, what is in it, and when it last changed. Press Return to use it, or pick one
  used before or in another location, such as a copy on a backup drive. Nothing is
  opened until you choose, and a folder without a database is asked about rather
  than quietly given an empty one.
- **Edit the directory any time** — **Edit ▸ Edit Databases…** (⇧⌘D) shows every
  operator in a spreadsheet you can search and type straight into, with no net
  running. Each cell is saved as you leave it; if it can't be, your text stays and a
  notice says why. **Add Operators…** (⇧⌘K) takes call signs in the same autofilling grid as
  check-ins, but saves them to the directory only: for people you hear on a net
  someone else is running, or to add a note to someone you know.
- **Database manager** — the same window reviews the report log, and backs up or
  erases either database. The Edit menu also has **Report Database** and **Operator
  Directory** submenus with *Edit / Back Up / Erase* for each.
- **Local operator directory** — every station you submit is remembered in its
  own `users.sqlite` database. Later check-ins are filled in from that local
  directory, and **QRZ is only queried for stations not already known**. Nicknames
  and notes you add are kept there and reused automatically. This database is
  deliberately **separate** from the report log, so erasing report history never
  loses your operators, and each can be backed up on its own.
- **Two PDFs per net** — generates a *check-in list* PDF (the roster table) and a
  separate *net report* PDF (the hand-drawn ARRL radiogram form, "Oregon D1 Net
  Report …"), rendered with CoreGraphics/CoreText (the Swift equivalent of the
  original ReportLab output).
- **SQLite report database** — every net report is logged to a `netreport.sqlite`
  database with an auto-incrementing message number. The database and the report
  PDFs live together in one **data folder**; point that folder at a synced or
  network location (iCloud, OneDrive, an SMB share) and several computers can
  share the same database. A single self-contained file — no server to run.
- **Guided first-run setup** — the first launch on a machine walks through a
  four-step wizard: QRZ sign-in (skippable), where the data lives, how each
  database gets its starting contents, and a summary. See
  [First-run setup](#first-run-setup) below.
- **Back up & erase** — back up the database to a file at any time, or erase it to
  start fresh (with a warning and an offer to back up first). Available in the
  in-app **Database** panel and under the **File** menu.

Output is written under the data folder (default **`~/Documents/Net Report/`**):

```
~/Documents/Net Report/
├─ Checkin List/   checkin_list_YYYYMMDD_HHMMSS.pdf
├─ Net Reports/    net_report_YYYYMMDD_HHMMSS.pdf
├─ netreport.sqlite   report log (message numbers, per-net totals)
└─ users.sqlite       local operator directory (separate database)
```

Each report carries a date **and time** stamp, so generating a new report never
overwrites an earlier one. **Generating a report always writes both PDFs** — the
check-in list and the net report together.

Either kind can be filed somewhere else entirely: **File ▸ Report Destinations**
chooses a folder for check-in lists and another for net reports independently
(with *Use Default Folders* to put them back under the data folder). Handy for
sending net reports straight into a synced folder the NTS liaison can see while
keeping check-in lists local.

## First-run setup

The first time Net Report runs on a machine it opens a setup wizard:

1. **QRZ.com Account** — sign in with your own QRZ login, with an optional
   *Save to my Keychain*. **Skip — don't use QRZ** moves on without it; you can
   still run a net and type station details by hand, and sign in later from
   **File ▸ QRZ Account…**
2. **Data Location** — choose the folder holding the databases and report PDFs.
   Point it at a synced or network folder to share with another computer. The
   step reports what it found there (*"3 net reports · 42 operators — these will
   be used as-is"*), so a **new computer picks up existing databases** rather
   than starting over.
3. **Starting Data** — shown only when the folder has no data yet. Each database
   is set up independently:
   - *Operator Directory*: **Import CSV…** or **Start Empty** (it fills itself in
     as you look call signs up). The CSV needs a header row with a call sign
     column; `name`/`first_name`/`last_name`, `nickname`, `street`, `city`,
     `county`, `state`, and `notes` are optional and matched by name, so column
     order doesn't matter.
   - *Net Report Log*: **Import CSV…** (original `message_index.csv` format),
     **Start at number** *n*, or **Start Fresh (1)**.
4. **All Set** — a summary of the choices, then straight to the main window.

Re-run it any time with **File ▸ Run Setup Again…**. The "setup completed" flag
is stored per-machine, not in the database, which is what makes step 2 appear on
a new computer even when the shared folder is already populated.

### Sharing the database across computers

Choose **Choose Another Location…** when the app opens, or **File ▸ Choose
Database…** later, and pick a folder that syncs or is network-mounted. The app keeps the database as a single rollback-journaled file
(not WAL) specifically so it stays a clean single file safe to sync. This suits a
weekly net with one operator writing at a time; it is not designed for two
computers writing simultaneously.

### Using a copy on a backup drive

Pick the folder on the drive in the same way. What is in it decides what happens:

- **A copy of the whole data folder** is used as it is.
- **Files made with Back Up…** are left untouched. The app offers to set up a
  database beside them from the newest of each kind.

Changes and report PDFs are then saved on that drive, not in your usual folder, and
the two are not merged. The app opens with the last one used as *Current*, so check
which that is before the next net.

If the drive is disconnected while in use, reconnect it and choose the database
again. Anything typed in the directory that couldn't be saved is saved then.

## Project layout

```
Net Report/
├─ Package.swift
├─ Sources/
│  ├─ NetReportKit/         Platform-agnostic core (testable, no UI)
│  │  ├─ HamRecord.swift        Station + check-in models
│  │  ├─ QRZClient.swift        QRZ XML API client (actor)
│  │  ├─ QRZResponseParser.swift  XMLParser-based response reader
│  │  ├─ SQLiteStore.swift      Shared SQLite plumbing (open, backup, helpers)
│  │  ├─ DataFolder.swift       What a folder holds, before it is opened
│  │  ├─ NetDatabase.swift      Report log: numbering, CSV import, erase
│  │  ├─ UserDatabase.swift     Local operator directory (separate database)
│  │  ├─ NTSForm.swift          NTS field computation + report orchestration
│  │  └─ RadiogramPDF.swift     CoreGraphics radiogram + table renderer
│  └─ NetReport/            SwiftUI application
│     ├─ NetReportApp.swift     @main entry point, windows + menu commands
│     ├─ FontSettings.swift     Per-box UI font sizes (persisted)
│     ├─ KeychainStore.swift    QRZ credentials in the macOS Keychain
│     ├─ NetSession.swift       @Observable workflow model
│     ├─ DatabaseChoiceView.swift  The opening page
│     ├─ OperatorDirectoryView.swift  Editable directory, and Add Operators
│     ├─ CheckInBatch.swift     The spreadsheet's rows and their autofill
│     ├─ CheckInSheetView.swift  Spreadsheet, Break summary, and Edit windows
│     ├─ ContentView.swift      Operator bar, check-in table, report panel, log
│     ├─ SetupWizardView.swift  First-run setup (QRZ, location, import)
│     ├─ AnnouncementsView.swift  Announcements / QST window
│     └─ DatabaseManagerView.swift  Browse, edit, back up, erase both databases
├─ Tests/NetReportKitTests/ swift-testing unit tests for the core
├─ Tests/NetReportTests/    Tests of a net from start to report (fake QRZ, temp data)
├─ Resources/AppIcon.icns   App icon, drawn by scripts/make-icon.swift
└─ scripts/build-app.sh     Bundle + ad-hoc sign NetReport.app
```

## Install (no build required)

Download the `.dmg` from the [latest release][releases], open it, and drag
**NetReport.app** onto the **Applications** shortcut.

[releases]: https://github.com/kidvelvet/Net-Report/releases

### First launch: macOS says it can't verify the app

The app is ad-hoc signed, not signed with a paid Apple Developer ID and not
notarized, so macOS blocks it the first time. This is expected and is not a
sign that anything is wrong with the download — it is what macOS does with any
app that hasn't been through Apple's paid signing process.

To open it:

1. Install it to **Applications** first, then double-click **NetReport.app** there.
   macOS refuses to open it. Click **Done** (not *Move to Trash*).
2. Open **System Settings ▸ Privacy & Security** and scroll down to **Security**.
3. Next to the message about NetReport, click **Open Anyway**, then confirm with
   your login password. The button is only there for about an hour after step 1.

On macOS 14 (Sonoma) you can instead right-click the app and choose **Open**.
Newer versions of macOS no longer accept that shortcut.

Only needed once; afterwards it opens normally. If you prefer the command line,
`xattr -d com.apple.quarantine /Applications/NetReport.app` does the same thing.

Verify your download against the SHA-256 published in the release notes:

```bash
shasum -a 256 ~/Downloads/NetReport-<version>.dmg
```

## Build & run

Requires the Swift 6 toolchain (Xcode or Command Line Tools).

```bash
# Run from source
swift run NetReport

# Run the unit tests (swift-testing)
swift test

# Build a self-contained, ad-hoc-signed app bundle and install it
bash scripts/build-app.sh
open ~/Applications/NetReport.app

# Build a distributable disk image in dist/ (uses only built-in macOS tools)
VERSION=1.2.0 bash scripts/build-dmg.sh
```

The build script stages the bundle in `dist/` and then installs (replacing) it
into **`~/Applications`** on every run. `~/Applications` is used because this
account can't write to the system `/Applications` without an admin password; to
target the system folder instead, run with `INSTALL_DIR=/Applications` (needs
write access there), or `SKIP_INSTALL=1` to build without installing.

### Cutting a release

`scripts/release.sh` does the whole thing in one command — checks, tests, disk
image, tag, and a published GitHub release with the image attached:

```bash
bash scripts/release.sh 1.2.0
bash scripts/release.sh 1.2.0 --dry-run              # check and build, publish nothing
bash scripts/release.sh 1.2.0 --notes-file notes.md  # hand-written "What's new"
```

It refuses to publish from a dirty tree, an out-of-sync branch, a failing test
run, or a version that already has a tag or release, and it only pushes the tag
once the image has built. Because a published release and its tag can't be
changed (see *Security & privacy notes*), a mistake has to be fixed with a new
version, so every check runs first. Without `--notes-file` it generates notes from the
commit subjects since the previous tag, with the install, Gatekeeper, and
checksum sections filled in automatically. Requires the
[GitHub CLI](https://cli.github.com) (`gh auth login` once).

`build-dmg.sh` produces `dist/NetReport-<version>.dmg` containing the app and an
Applications shortcut, and prints the image's SHA-256 for the release notes. It
is ad-hoc signed for the reason above; the script's header documents the
`codesign` / `notarytool` commands to sign and notarize properly if you have a
Developer ID.

> **Note:** `swift test` uses the Xcode toolchain. If a freshly installed Xcode
> blocks the toolchain with a license prompt, run `sudo xcodebuild -license accept`
> once. To build (not test) against Command Line Tools instead, prefix commands
> with `DEVELOPER_DIR=/Library/Developer/CommandLineTools`.

## QRZ credentials

There is **no built-in account** — each operator signs in with their own QRZ.com
login. On first launch a sign-in sheet asks for your user name and password, with
an optional **"Save to my Keychain"**. Saved logins live in the macOS Keychain
only; they are never written to a file, to `UserDefaults`, or into the report
database. The login is verified against QRZ before it is stored.

Manage the account from **File ▸ QRZ Account…** (change accounts) or
**File ▸ Sign Out of QRZ** (forget the saved login), or click the QRZ status
button in the Net Control bar.

For headless or scripted runs you can supply credentials via the environment
instead, which bypasses both the Keychain and the prompt. Read the password out
of the Keychain rather than typing it — a literal password on the command line
is saved to your shell history in clear text:

```bash
QRZ_USERNAME=YOURCALL QRZ_PASSWORD="$(security find-generic-password -s com.w7skw.netreport.qrz -w)" swift run NetReport
```

A QRZ XML subscription is required for full address data.

> **Ad-hoc signing and the Keychain.** Every rebuild changes the app's code
> signature, so macOS treats each build as a new program and re-asks for
> Keychain access. Choosing "Always Allow" grants that access permanently to
> *that build only*, so you will be asked again after the next rebuild. Signing
> with a stable Developer ID certificate removes the prompts properly; prefer
> that over clicking through repeatedly.

## Usage

On a brand-new install you'll see the [setup wizard](#first-run-setup) first.

Each time it opens, choose the database to use (Return for the current one). Then:

1. Enter your call sign and **Start Net** — you are looked up and added as the
   first check-in.
2. Click **Add Check-ins…** (⌘K) and type each call sign as you hear it. The rest
   of the row fills in; change or add anything, including a nickname and notes.
   Tab moves across, Return goes to the next call sign, and the arrow keys move
   up and down. The mark beside a call sign shows where its details came from:
   your directory, QRZ, or nowhere (type them in).
3. Press **Break** (⌘B) to see everyone you have taken down, recognize them, and
   correct anything by clicking it. **Submit** adds them to the net, logs the
   break, and is ready for the next round. **Submit and Close** returns to the main
   screen, as does **Break** when nobody new has checked in.

   Right-click a row in the check-in list to **Edit** or **Delete** it (deleting
   asks "Delete &lt;call sign&gt;?" first).
4. Enter the **receiving station** (or tick **NTS** on its row) and an optional
   **nickname** for that operator, then **Close Net…**. Answer how many additional
   pieces of traffic were passed and choose **Create Reports**. Both PDFs are
   written and the report is logged to the database; use **Open Check-in List** /
   **Open Net Report** / **Reveal Folder**. The net stays on screen until **New
   Net**, so a late correction can still be made and the net closed again. You are
   then asked whether to keep the message number or make a new message. Keeping it
   updates the logged report and renames the original PDFs as backups
   (`…_backup.pdf`) in the same folder; nothing is deleted.

## Security & privacy notes

- **Your QRZ password** lives only in the macOS Keychain, marked
  `WhenUnlockedThisDeviceOnly` and non-synchronizable, so it stays on this Mac
  and is excluded from backups and iCloud. It is never written to a file, to
  `UserDefaults`, or to the databases, and never appears in a URL or log line.
  The app contains no built-in account.
- **All SQL is parameterised.** Every statement is a literal with `?`
  placeholders; values from CSVs and QRZ are bound, never interpolated.
- **XML from QRZ is parsed with external entities disabled**, so a spoofed or
  compromised endpoint can't use an XXE payload to read local files. The
  credentialed login POST also refuses HTTP redirects, so it can't be bounced
  to another host with the password still attached.
- **Imported files are treated as untrusted.** CSV message numbers are
  range-checked, and the stored PDF path is only ever *revealed in Finder*,
  never opened or executed. An imported **backup database** is vetted before a
  single page is copied — size, SQLite's own integrity check, absence of
  triggers or views (a restore would otherwise adopt the source's schema), and
  the expected table and columns — so a crafted or mismatched file is rejected
  with your existing data intact. Values that arrive this way are re-clamped on
  read rather than trusted.
- **Shared data folders are treated as untrusted too.** The databases are
  refused if they carry triggers or views, or if a symlink stands in for the
  file. Reports are created with exclusive-create semantics, so they never
  overwrite an existing file or write through a link planted at the next
  report name. A taken name gets a numbered sibling (`…-2.pdf`).
- **Lookup results stay off disk** except in your operator directory. QRZ is
  queried through an ephemeral network session with no cache or cookies, and
  oversized replies are refused before parsing.
- **The app is signed with the hardened runtime**, which blocks injected
  libraries and debuggers from reaching the QRZ password in memory.
- **Published releases can't be rewritten.** From 1.2.1 on, releases are
  published as GitHub *immutable releases*: once out, neither the disk image nor
  the tag can be replaced. `gh release verify-asset v<version> <file>
  -R kidvelvet/Net-Report` checks a download against GitHub's signed record.
  Earlier releases predate this and have only their tags protected, by a ruleset
  that blocks moving or deleting `v*` tags. `main` can't be force-pushed or
  deleted. Every release lists its disk image's SHA-256.
- **Reporting a vulnerability:** see [SECURITY.md](SECURITY.md). Use GitHub's
  private reporting, not a public issue.
- **Your data never enters this repository.** `.gitignore` excludes the
  databases, PDFs, and any `*.csv` — those hold real names, addresses, and call
  signs of net participants. Example data in the source and tests uses the
  fictitious operator "Theodore Marks" at W1AW (ARRL's club station).

## Differences from the Python version

- GUI workflow instead of a terminal prompt loop (same feature set).
- PDF rendering uses CoreGraphics/CoreText rather than ReportLab — no third-party
  dependency, identical layout.
- Report history is a SQLite database (`netreport.sqlite`) rather than
  `message_index.csv`; the old CSV can be imported on first run.
- Output defaults to `~/Documents/Net Report/` (relocatable) rather than the
  current working directory.
