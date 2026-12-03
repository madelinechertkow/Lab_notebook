import Foundation
import Combine

final class NoteStore: ObservableObject {
    @Published var notebooks: [Notebook] = []
    @Published var notes: [Note] = []
    @Published var todos: [TodoItem] = []
    @Published var protocols: [LabProtocol] = []
    @Published var scheduledExperiments: [ScheduledExperiment] = []
    @Published var plateMapTemplates: [PlateMapTemplate] = []
    @Published var gelLadderPresets: [GelLadderPreset] = []
    @Published var codeEnvironments: [CodeEnvironment] = []
    @Published var paperEntries: [PaperEntry] = []
    @Published var linkedFiles: [LinkedFile] = []
    @Published var archiveFolders: [ArchiveFolder] = []
    @Published var standardCurves: [StandardCurve] = []
    @Published var labModeFilter: LabModeFilter = .all
    /// App-level preference: automatically mirror scheduled experiments to Apple Calendar.
    @Published var syncToAppleCalendar: Bool = false

    // Cross-window signals (not persisted): windows can't talk to each other directly,
    // so requests are parked on the shared store for the target window to pick up and clear.
    /// Set by the calendar window to ask the main window to open a specific note.
    @Published var pendingOpenNoteID: UUID?
    /// Set by the protocol editor to ask the calendar window to open a prefilled "new experiment" sheet.
    @Published var pendingScheduleProtocolID: UUID?
    /// Set when a note's protocol reference is clicked, to switch to that protocol.
    @Published var pendingOpenProtocolID: UUID?
    /// Set when a .cazzyprotocol file is opened from Finder; the protocol list imports it.
    @Published var pendingImportProtocolURL: URL?

    /// Bumped whenever undo/redo replaces the published state wholesale. Editor views that
    /// hold local @State copies (note editor, protocol editor) watch this to reload.
    @Published private(set) var undoTick = 0

    /// When the Save button / ⌘S last finished, for the brief "Saved" confirmation.
    @Published private(set) var lastManualSaveAt: Date?

    /// Set when an existing data.json couldn't be decoded (e.g. an app update changed the
    /// schema incompatibly). The raw file is backed up rather than discarded so nothing is
    /// permanently lost; this tells the UI to warn the user and point at the backup instead
    /// of silently working atop freshly-seeded sample data.
    @Published private(set) var dataRecoveryNotice: String?

    /// Mirrors notes into a Box Drive folder as Markdown after each save (see BoxBackupService).
    let boxBackup = BoxBackupService()

    private let fileURL: URL

    // Whole-state snapshots make undo trivially correct for every mutation because all
    // writes funnel through save(). Rapid-fire saves (typing persists per keystroke) are
    // coalesced so one undo steps back a whole burst, not one character.
    private var undoStack: [SavedData] = []
    private var redoStack: [SavedData] = []
    private var lastSavedState: SavedData?
    private var lastUndoPushAt: Date?
    private static let undoCoalescingInterval: TimeInterval = 2.0
    private static let undoStackLimit = 100

    init() {
        let dir = CazzyDataLocation.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("data.json")
        if let raw = UserDefaults.standard.string(forKey: "labModeFilter"), let mode = LabModeFilter(rawValue: raw) {
            self.labModeFilter = mode
        }
        self.syncToAppleCalendar = UserDefaults.standard.bool(forKey: "syncToAppleCalendar")
        backUpDataIfAppWasUpdated()
        load()
        // Catch up on anything that changed while backup was off or the folder was unreachable.
        boxBackup.scheduleBackup(notes: notes, notebooks: notebooks, protocols: protocols)
    }

    func setLabModeFilter(_ mode: LabModeFilter) {
        labModeFilter = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "labModeFilter")
    }

    func setSyncToAppleCalendar(_ enabled: Bool) {
        syncToAppleCalendar = enabled
        UserDefaults.standard.set(enabled, forKey: "syncToAppleCalendar")
    }

    func visibleNotebooks() -> [Notebook] {
        notebooks.filter { labModeFilter.matches($0.labMode) && !$0.isArchived }
    }

    func archivedNotebooks() -> [Notebook] {
        notebooks.filter { $0.isArchived }
    }

    /// Hides a notebook from the sidebar and "All Notes" without touching its notes —
    /// the reversible first step before a permanent deleteNotebook(_:). Refuses to
    /// archive the last non-archived notebook, since note creation always needs
    /// somewhere to land.
    @discardableResult
    func archiveNotebook(_ notebook: Notebook) -> Bool {
        guard notebooks.filter({ !$0.isArchived }).count > 1 else { return false }
        guard let index = notebooks.firstIndex(where: { $0.id == notebook.id }) else { return false }
        notebooks[index].isArchived = true
        save()
        return true
    }

    func unarchiveNotebook(_ notebook: Notebook) {
        guard let index = notebooks.firstIndex(where: { $0.id == notebook.id }) else { return }
        notebooks[index].isArchived = false
        notebooks[index].archiveFolderID = nil
        save()
    }

    /// Whether deleting this notebook would leave at least one active (unarchived)
    /// notebook for new notes to land in. Deleting an archived notebook never lowers
    /// the active count; deleting an active one must leave another active behind.
    /// Mirrors archiveNotebook(_:)'s "keep one unarchived" rule so the two can't drift.
    func canDeleteNotebook(_ notebook: Notebook) -> Bool {
        let activeCount = notebooks.filter { !$0.isArchived }.count
        let remainingActive = activeCount - (notebook.isArchived ? 0 : 1)
        return remainingActive >= 1
    }

    /// Deletes a notebook and every note inside it (notes have no other home,
    /// so leaving them behind would just make them silently unreachable).
    /// Refuses to delete the last active notebook, since note creation always
    /// needs somewhere unarchived to land. Goes through save() like everything
    /// else, so it's fully covered by app-wide undo if this was a mistake.
    @discardableResult
    func deleteNotebook(_ notebook: Notebook) -> Bool {
        guard canDeleteNotebook(notebook) else { return false }
        notes.removeAll { $0.notebookID == notebook.id }
        linkedFiles.removeAll { $0.notebookID == notebook.id }
        notebooks.removeAll { $0.id == notebook.id }
        save()
        return true
    }

    @discardableResult
    func createNotebook(name: String, symbol: String, labMode: LabMode?) -> Notebook {
        let notebook = Notebook(name: name, symbol: symbol, colorIndex: notebooks.count, labMode: labMode)
        notebooks.append(notebook)
        save()
        return notebook
    }

    /// Reorders notebooks by drag-and-drop in the sidebar. The offsets are relative to
    /// visibleNotebooks() (what's actually shown), so this reorders that subsequence
    /// in place within the full notebooks array — archived/other-lab-mode notebooks
    /// interleaved in between keep their existing positions.
    func moveNotebooks(fromVisibleOffsets source: IndexSet, toVisibleOffset destination: Int) {
        var visible = visibleNotebooks()
        visible.move(fromOffsets: source, toOffset: destination)
        var reordered = visible.makeIterator()
        let visibleIDs = Set(visible.map { $0.id })
        notebooks = notebooks.map { notebook in
            visibleIDs.contains(notebook.id) ? (reordered.next() ?? notebook) : notebook
        }
        save()
    }

    private struct SavedData: Codable, Equatable {
        var notebooks: [Notebook]
        var notes: [Note]
        var todos: [TodoItem]
        var protocols: [LabProtocol]
        var scheduledExperiments: [ScheduledExperiment]
        var plateMapTemplates: [PlateMapTemplate]
        var gelLadderPresets: [GelLadderPreset]
        var codeEnvironments: [CodeEnvironment]
        var paperEntries: [PaperEntry]
        var linkedFiles: [LinkedFile]
        var archiveFolders: [ArchiveFolder]
        var standardCurves: [StandardCurve]

        enum CodingKeys: String, CodingKey {
            case notebooks, notes, todos, protocols, scheduledExperiments, plateMapTemplates, gelLadderPresets, codeEnvironments, paperEntries, linkedFiles, archiveFolders, standardCurves
        }

        init(notebooks: [Notebook], notes: [Note], todos: [TodoItem], protocols: [LabProtocol], scheduledExperiments: [ScheduledExperiment], plateMapTemplates: [PlateMapTemplate], gelLadderPresets: [GelLadderPreset], codeEnvironments: [CodeEnvironment], paperEntries: [PaperEntry], linkedFiles: [LinkedFile], archiveFolders: [ArchiveFolder], standardCurves: [StandardCurve]) {
            self.notebooks = notebooks
            self.notes = notes
            self.todos = todos
            self.protocols = protocols
            self.scheduledExperiments = scheduledExperiments
            self.plateMapTemplates = plateMapTemplates
            self.gelLadderPresets = gelLadderPresets
            self.codeEnvironments = codeEnvironments
            self.paperEntries = paperEntries
            self.linkedFiles = linkedFiles
            self.archiveFolders = archiveFolders
            self.standardCurves = standardCurves
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            notebooks = try container.decode([Notebook].self, forKey: .notebooks)
            notes = try container.decode([Note].self, forKey: .notes)
            todos = try container.decodeIfPresent([TodoItem].self, forKey: .todos) ?? []
            protocols = try container.decodeIfPresent([LabProtocol].self, forKey: .protocols) ?? []
            scheduledExperiments = try container.decodeIfPresent([ScheduledExperiment].self, forKey: .scheduledExperiments) ?? []
            plateMapTemplates = try container.decodeIfPresent([PlateMapTemplate].self, forKey: .plateMapTemplates) ?? []
            gelLadderPresets = try container.decodeIfPresent([GelLadderPreset].self, forKey: .gelLadderPresets) ?? []
            codeEnvironments = try container.decodeIfPresent([CodeEnvironment].self, forKey: .codeEnvironments) ?? []
            paperEntries = try container.decodeIfPresent([PaperEntry].self, forKey: .paperEntries) ?? []
            linkedFiles = try container.decodeIfPresent([LinkedFile].self, forKey: .linkedFiles) ?? []
            archiveFolders = try container.decodeIfPresent([ArchiveFolder].self, forKey: .archiveFolders) ?? []
            standardCurves = try container.decodeIfPresent([StandardCurve].self, forKey: .standardCurves) ?? []
        }
    }

    func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            // No data.json at all — genuinely first launch, safe to seed samples.
            seedDefaults()
            return
        }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(SavedData.self, from: data) else {
            // A real data file exists but couldn't be read (e.g. an app update from the
            // git repo changed the model in an incompatible way, or the file got
            // corrupted). Falling back to seedDefaults() here would look fine in the UI
            // but the very next save() would overwrite data.json with sample data,
            // permanently destroying the user's real notes. Back the unreadable file up
            // untouched instead, and only show sample data in memory.
            backUpUnreadableDataFile()
            seedDefaults()
            return
        }
        self.notebooks = decoded.notebooks
        self.notes = decoded.notes
        self.todos = decoded.todos
        self.protocols = decoded.protocols
        self.scheduledExperiments = decoded.scheduledExperiments
        self.plateMapTemplates = decoded.plateMapTemplates
        self.gelLadderPresets = decoded.gelLadderPresets
        self.codeEnvironments = decoded.codeEnvironments
        self.paperEntries = decoded.paperEntries
        self.linkedFiles = decoded.linkedFiles
        self.archiveFolders = decoded.archiveFolders
        self.standardCurves = decoded.standardCurves
        self.lastSavedState = decoded
    }

    /// The first time a new version of Cazzy opens, copy data.json aside before this version
    /// reads (and later rewrites) it — so installing an update over an old copy can never cost
    /// any notes, even if a future change to the data format went wrong. Your data never lives
    /// inside Cazzy.app itself, so replacing the app leaves it in place either way; this is the
    /// extra safety net on top of that.
    private func backUpDataIfAppWasUpdated() {
        // Only the real app bundle; a raw dev binary has no version to compare.
        guard CazzyDataLocation.testOverride == nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let key = "lastLaunchedBuild"
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = "\(version) (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let previous = UserDefaults.standard.string(forKey: key)
        guard previous != build else { return }
        defer { UserDefaults.standard.set(build, forKey: key) }
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }  // brand-new install

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let dir = fileURL.deletingLastPathComponent()
        let backupURL = dir.appendingPathComponent("data-before-update-to-\(version)-\(formatter.string(from: Date())).json")
        try? fm.copyItem(at: fileURL, to: backupURL)
    }

    private func backUpUnreadableDataFile() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let backupURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent("data-recovered-\(formatter.string(from: Date())).json")
        try? FileManager.default.copyItem(at: fileURL, to: backupURL)
        dataRecoveryNotice = "Your saved notebook data couldn't be read, possibly because of an app update. "
            + "It has NOT been deleted — a copy was saved to:\n\(backupURL.path)\n\n"
            + "The app is currently showing sample notebooks. Contact the developer with that backup file to recover your notes."
    }

    func dismissDataRecoveryNotice() {
        dataRecoveryNotice = nil
    }

    func save() {
        let current = currentState()
        recordUndoSnapshot(before: current)
        persist(current)
    }

    /// The Save button / ⌘S. Everything is already saved automatically as you work; this
    /// makes it explicit: any editor still holding typing (the protocol editor waits for a
    /// pause) writes it now, data.json is rewritten and checked, and Box gets a copy right
    /// away instead of at the next 5-minute tick. Returns an error message if the write failed.
    @discardableResult
    func saveNow() -> String? {
        NotificationCenter.default.post(name: .cazzyFlushPendingEdits, object: nil)
        let state = currentState()
        recordUndoSnapshot(before: state)
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: .atomic)
            // Read it back so "Saved" means the file on disk really holds this state.
            let written = try Data(contentsOf: fileURL)
            guard (try? JSONDecoder().decode(SavedData.self, from: written)) == state else {
                return "The saved file couldn't be read back correctly."
            }
            lastSavedState = state
        } catch {
            return error.localizedDescription
        }
        if boxBackup.isEnabled, boxBackup.folderURL != nil {
            boxBackup.backUpNow(notes: state.notes, notebooks: state.notebooks, protocols: state.protocols)
        }
        lastManualSaveAt = Date()
        return nil
    }

    private func currentState() -> SavedData {
        SavedData(notebooks: notebooks, notes: notes, todos: todos, protocols: protocols, scheduledExperiments: scheduledExperiments, plateMapTemplates: plateMapTemplates, gelLadderPresets: gelLadderPresets, codeEnvironments: codeEnvironments, paperEntries: paperEntries, linkedFiles: linkedFiles, archiveFolders: archiveFolders, standardCurves: standardCurves)
    }

    private func persist(_ state: SavedData) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        lastSavedState = state
        boxBackup.scheduleBackup(notes: state.notes, notebooks: state.notebooks, protocols: state.protocols)
    }

    // MARK: - Undo / Redo (⌘Z / ⇧⌘Z, app-wide)

    private func recordUndoSnapshot(before current: SavedData) {
        guard let previous = lastSavedState, previous != current else { return }
        redoStack.removeAll()
        let now = Date()
        // Within the coalescing window, the stack keeps the burst's starting state.
        if let lastPush = lastUndoPushAt, now.timeIntervalSince(lastPush) < Self.undoCoalescingInterval { return }
        undoStack.append(previous)
        if undoStack.count > Self.undoStackLimit {
            undoStack.removeFirst()
        }
        lastUndoPushAt = now
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(currentState())
        applyRestoredState(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentState())
        applyRestoredState(next)
    }

    private func applyRestoredState(_ state: SavedData) {
        notebooks = state.notebooks
        notes = state.notes
        todos = state.todos
        protocols = state.protocols
        scheduledExperiments = state.scheduledExperiments
        plateMapTemplates = state.plateMapTemplates
        gelLadderPresets = state.gelLadderPresets
        codeEnvironments = state.codeEnvironments
        paperEntries = state.paperEntries
        linkedFiles = state.linkedFiles
        archiveFolders = state.archiveFolders
        standardCurves = state.standardCurves
        // Break the coalescing window so the next edit gets its own undo step.
        lastUndoPushAt = nil
        persist(state)
        undoTick += 1
    }

    /// `tag` scopes to notes carrying that exact tag, independent of `notebookID` — tags are
    /// a cross-cutting grouping, so selecting one in the sidebar passes `notebookID: nil` to
    /// search across every visible notebook rather than confining it to whichever notebook
    /// happened to be selected before.
    func notes(in notebookID: UUID?, tag: String? = nil) -> [Note] {
        let scoped: [Note]
        if let notebookID {
            scoped = notes.filter { $0.notebookID == notebookID && !$0.isArchived }
        } else {
            let visibleIDs = Set(visibleNotebooks().map { $0.id })
            scoped = notes.filter { visibleIDs.contains($0.notebookID) && !$0.isArchived }
        }
        let filtered = tag.map { t in scoped.filter { $0.tags.contains(t) } } ?? scoped
        return filtered.sorted { $0.sortIndex > $1.sortIndex }
    }

    /// Archived notes for the same scope as notes(in:tag:) — nil notebookID means "All Notes" scope.
    func archivedNotes(in notebookID: UUID?, tag: String? = nil) -> [Note] {
        let scoped: [Note]
        if let notebookID {
            scoped = notes.filter { $0.notebookID == notebookID && $0.isArchived }
        } else {
            let visibleIDs = Set(visibleNotebooks().map { $0.id })
            scoped = notes.filter { visibleIDs.contains($0.notebookID) && $0.isArchived }
        }
        let filtered = tag.map { t in scoped.filter { $0.tags.contains(t) } } ?? scoped
        return filtered.sorted { $0.sortIndex > $1.sortIndex }
    }

    func search(_ query: String, in notebookID: UUID?, tag: String? = nil) -> [Note] {
        let base = notes(in: notebookID, tag: tag)
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return base }
        let q = query.lowercased()
        return base.filter {
            $0.title.lowercased().contains(q)
                || $0.content.lowercased().contains(q)
                || $0.tags.contains(where: { $0.lowercased().contains(q) })
        }
    }

    @discardableResult
    func createNote(in notebookID: UUID, title: String = "Untitled", content: String = "") -> Note {
        let note = Note(notebookID: notebookID, title: title, content: content)
        notes.append(note)
        save()
        return note
    }

    func updateNote(_ note: Note) {
        guard let idx = notes.firstIndex(where: { $0.id == note.id }) else { return }
        var updated = note
        updated.updatedAt = Date()
        notes[idx] = updated
        save()
    }

    /// Reorders notes via List's onMove. `orderedNotes` is the exact on-screen (descending
    /// sortIndex) list at the moment of the drag; `source`/`destination` use the same
    /// convention as Array.move(fromOffsets:toOffset:) — what onMove hands back directly.
    /// Only the dragged note's sortIndex changes, to a fractional value squeezed between its
    /// new neighbors, so a drag never disturbs any other note's position, including ones
    /// outside the current notebook/tag/search scope it happened in.
    func moveNote(fromOffsets source: IndexSet, toOffset destination: Int, in orderedNotes: [Note]) {
        guard let fromIndex = source.first,
              orderedNotes.indices.contains(fromIndex),
              let noteIndex = notes.firstIndex(where: { $0.id == orderedNotes[fromIndex].id })
        else { return }

        var display = orderedNotes
        display.move(fromOffsets: source, toOffset: destination)

        guard let newIndex = display.firstIndex(where: { $0.id == orderedNotes[fromIndex].id }) else { return }
        let before = newIndex > 0 ? display[newIndex - 1].sortIndex : nil
        let after = newIndex < display.count - 1 ? display[newIndex + 1].sortIndex : nil

        let newSortIndex: Double
        switch (before, after) {
        case let (b?, a?): newSortIndex = (b + a) / 2
        case let (b?, nil): newSortIndex = b - 1
        case let (nil, a?): newSortIndex = a + 1
        case (nil, nil): return
        }

        notes[noteIndex].sortIndex = newSortIndex
        save()
    }

    func deleteNote(_ note: Note) {
        notes.removeAll { $0.id == note.id }
        save()
    }

    func archiveNote(_ note: Note) {
        guard let idx = notes.firstIndex(where: { $0.id == note.id }) else { return }
        notes[idx].isArchived = true
        save()
    }

    func unarchiveNote(_ note: Note) {
        guard let idx = notes.firstIndex(where: { $0.id == note.id }) else { return }
        notes[idx].isArchived = false
        notes[idx].archiveFolderID = nil
        save()
    }

    func allTags() -> [String] {
        let visibleIDs = Set(visibleNotebooks().map { $0.id })
        return Array(Set(notes.filter { visibleIDs.contains($0.notebookID) }.flatMap { $0.tags })).sorted()
    }

    private func seedDefaults() {
        let defaultNotebooks = Notebook.defaults()
        notebooks = defaultNotebooks

        func id(_ name: String) -> UUID {
            defaultNotebooks.first(where: { $0.name == name })!.id
        }

        notes = [
            Note(
                notebookID: id("Lab Notebook"),
                title: "Entry template — [date] [session/experiment name]",
                content: """
                # [Date] — [Session or experiment title]

                **Objective:** What question is today's work trying to answer?

                ## Setup / Methods
                - Materials, instruments, or samples used
                - Parameters or conditions tested
                - Any deviations from the standard protocol

                ## Observations / Results
                - What happened? Include raw numbers, readings, or where the data/figures are saved
                - Anything unexpected

                ## Next steps
                - [ ] Follow-up experiment or analysis
                - [ ] Something to double-check
                - [ ] Data to back up or file away
                """,
                tags: ["template"]
            ),
            Note(
                notebookID: id("Protocols"),
                title: "Protocol template",
                content: """
                # [Protocol name] — v1

                **Purpose:** What this procedure accomplishes and when to use it.

                ## Materials / Equipment
                - Item 1
                - Item 2
                - Item 3

                ## Steps
                - [ ] Step 1
                - [ ] Step 2
                - [ ] Step 3
                - [ ] Step 4

                ## Notes
                `Expected outcome or key parameter to watch`
                """,
                tags: ["protocol"]
            ),
            Note(
                notebookID: id("Analysis Notebook"),
                title: "Entry template — [date] [analysis or run name]",
                content: """
                # [Date] — [Analysis or run name]

                **Objective:** What question is this analysis trying to answer?

                ## Inputs
                - Dataset(s) or source files used
                - Parameters or config for this run

                ## Method
                - Script, notebook, or pipeline used
                - Key steps or transformations applied

                ## Results
                - Summary of output, key numbers, or where plots/figures are saved
                - Anything unexpected

                ## Next steps
                - [ ] Follow-up analysis
                - [ ] Something to re-run with different parameters
                - [ ] Results to write up
                """,
                tags: ["template"]
            ),
            Note(
                notebookID: id("Scripts & Workflows"),
                title: "Script / workflow template",
                content: """
                # [Script or workflow name]

                **Purpose:** What this script/workflow does and when to use it.

                ## Usage
                `command or entry point here`

                ## Inputs
                - Required files, arguments, or environment variables

                ## Outputs
                - What it produces and where

                ## Dependencies
                - Environment, packages, or versions needed

                ## Notes
                - Known issues, edge cases, or things to remember
                """,
                tags: ["workflow"]
            ),
            Note(
                notebookID: id("Literature Notes"),
                title: "Paper summary template",
                content: """
                # [Author et al., Year] — *[Journal]*

                **Title:** Paper title here

                ## Key points
                - Main claim or finding
                - Method or approach used
                - How they validated it

                ## My take
                - Strengths and weaknesses of the approach
                - How this connects to my own work

                ## Questions for group
                - [ ] Something worth raising in journal club or lab meeting
                """,
                tags: ["journal-club"]
            ),
            Note(
                notebookID: id("Meeting Notes"),
                title: "Meeting template",
                content: """
                # [Meeting type] — [date]

                **Attendees:**

                ## Updates
                - What's been done since last time
                - What's currently in progress

                ## Action items
                - [ ] Task 1
                - [ ] Task 2
                - [ ] Task 3
                """,
                tags: ["meeting"]
            ),
            Note(
                notebookID: id("Ideas & Hypotheses"),
                title: "Hypothesis template",
                content: """
                # Hypothesis

                State the idea in one sentence — what do you think is true, and why?

                ## Reasoning
                - What existing evidence or observation motivates this?

                ## Possible test
                - How could this be tested or falsified?

                ## Why it matters
                - What would change if this turned out to be true?
                """,
                tags: ["hypothesis"]
            ),
            Note(
                notebookID: id("Thesis & Writing"),
                title: "Chapter / section outline",
                content: """
                # [Chapter or paper title]

                ## Sections
                1. Background / motivation
                2. Methods
                3. Results
                4. Discussion
                5. Conclusion

                *Draft target: [date]*
                """,
                tags: ["writing"]
            ),
        ]
        save()
    }
}

extension Notification.Name {
    /// Posted by NoteStore.saveNow(): editors holding unsaved typing write it to the store.
    static let cazzyFlushPendingEdits = Notification.Name("CazzyFlushPendingEdits")
}

/// Where data.json lives. Normally ~/Library/Application Support/Cazzy; the CAZZY_DATA_DIR
/// environment variable points a test launch at a copy instead, so trying out a new build
/// can never touch the real notebook (Box backup is also switched off for such a launch).
enum CazzyDataLocation {
    static let testOverride: URL? = {
        guard let path = ProcessInfo.processInfo.environment["CAZZY_DATA_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }()

    static var directory: URL {
        if let testOverride { return testOverride }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("Cazzy", isDirectory: true)
    }
}
