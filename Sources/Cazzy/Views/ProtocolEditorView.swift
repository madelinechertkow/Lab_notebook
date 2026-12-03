import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ProtocolEditorView: View {
    @EnvironmentObject var store: NoteStore
    @EnvironmentObject var theme: ThemeStore
    let protocolID: UUID

    @State private var name: String = ""
    @State private var purpose: String = ""
    @State private var buffers: [BufferRecipe] = []
    @State private var reagents: [Reagent] = []
    @State private var steps: [ProtocolStep] = []
    @State private var tags: [String] = []
    @State private var newTag: String = ""
    @State private var manualTotalMinutes: Int?
    @Environment(\.openWindow) private var openWindow

    @State private var showingSaveVersionPopover = false
    @State private var changeNoteDraft = ""
    @State private var showingVersionHistory = false
    @State private var versionPendingRestore: ProtocolVersion?
    @State private var exportErrorMessage: String?
    @State private var draggedStepID: UUID?
    @State private var draggedReagentID: UUID?
    @State private var isViewing = false
    /// What's been ticked off in View mode. Lives here (not in the run view) so flipping to Edit
    /// to fix a typo mid-experiment doesn't lose your place; cleared when switching protocols.
    @State private var runChecked: Set<UUID> = []
    /// The protocol the fields above were loaded from. This view is reused when you click a
    /// different protocol, so for a moment `protocolID` is the new one while the fields still
    /// hold the old one's contents; a text box committing on focus loss in that moment used to
    /// save the old protocol's contents over the new one. Saving always targets this ID instead.
    @State private var loadedProtocolID: UUID?
    /// A store write waiting for typing to pause (see `schedulePersist`).
    @State private var pendingPersist: DispatchWorkItem?
    private static let typingSaveDelay: TimeInterval = 0.4

    private var currentProtocol: LabProtocol? {
        store.protocols.first(where: { $0.id == protocolID })
    }

    var body: some View {
        VStack(spacing: 0) {
            if isViewing, let currentProtocol {
                viewModeHeader(currentProtocol)
                Divider().overlay(theme.divider).padding(.top, 10)
                ProtocolRunView(protocolItem: currentProtocol, checked: $runChecked)
            } else {
                editor
            }
        }
        .background(theme.editorBackground)
        .onAppear(perform: loadFromProtocol)
        // Pending typing must reach the store before anything else reads it or the view goes away.
        .onDisappear(perform: persist)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            persist()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cazzyFlushPendingEdits)) { _ in
            persist()
        }
        .onChange(of: protocolID) { newProtocolID in
            // `persist()` writes to `loadedProtocolID` — still the protocol being left.
            persist()
            runChecked = []
            // Load by the new ID handed to this closure, never `protocolID`: the closure can
            // still see the previous view's `protocolID`, which made the editor load the
            // protocol you'd just left — so it always trailed a click behind.
            loadFromProtocol(newProtocolID)
        }
        .onChange(of: isViewing) { _ in persist() }
        .onChange(of: store.undoTick) { _ in
            cancelPendingPersist()
            loadFromProtocol()
        }
        .alert(
            "Couldn't export protocol",
            isPresented: Binding(
                get: { exportErrorMessage != nil },
                set: { if !$0 { exportErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { exportErrorMessage = nil }
        } message: {
            Text(exportErrorMessage ?? "")
        }
        .alert(item: $versionPendingRestore) { version in
            Alert(
                title: Text("Restore v\(version.versionNumber)?"),
                message: Text("This replaces the current draft with v\(version.versionNumber). Your version history is kept either way — nothing is deleted."),
                primaryButton: .default(Text("Restore")) {
                    store.restoreVersion(version, in: protocolID)
                    loadFromProtocol()
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(theme.divider).padding(.top, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    purposeSection
                    usageSection
                    if let currentProtocol, store.protocolShows(.standardCurves, currentProtocol) {
                        standardCurvesSection
                    }
                    buffersSection
                    reagentsSection
                    stepsSection
                    if showingVersionHistory {
                        versionHistorySection
                    }
                }
                .padding(20)
            }
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - View mode

    private func viewModeHeader(_ protocolItem: LabProtocol) -> some View {
        let stepIDs = protocolItem.steps.filter { $0.kind == .step }.map(\.id)
        let doneCount = stepIDs.filter { runChecked.contains($0) }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(protocolItem.name.isEmpty ? "Untitled Protocol" : protocolItem.name)
                    .font(theme.displayFont(26))
                    .foregroundStyle(theme.textPrimary)
                if protocolItem.currentVersionNumber > 0 {
                    Text("v\(protocolItem.currentVersionNumber)")
                        .font(theme.bodyFont(12, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer()
                actionButton("pencil", "Edit") {
                    isViewing = false
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            HStack(spacing: 10) {
                if !stepIDs.isEmpty {
                    ProgressView(value: Double(doneCount), total: Double(stepIDs.count))
                        .frame(maxWidth: 200)
                        .tint(theme.accentDeep)
                    Text("\(doneCount) of \(stepIDs.count) steps done")
                        .font(theme.bodyFont(12))
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer()
                if !runChecked.isEmpty {
                    actionButton("arrow.counterclockwise", "Clear Ticks") {
                        runChecked = []
                    }
                }
                actionButton("printer", "Print") {
                    ProtocolPrinter.print(protocolItem)
                }
                exportMenu
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                TextField("Untitled Protocol", text: $name)
                    .textFieldStyle(.plain)
                    .font(theme.displayFont(24))
                    .foregroundStyle(theme.textPrimary)
                    .onChange(of: name) { _ in schedulePersist() }
                Spacer()
                if let currentProtocol, currentProtocol.currentVersionNumber > 0 {
                    Text("v\(currentProtocol.currentVersionNumber)")
                        .font(theme.bodyFont(12, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.top, 6)
                }
            }

            TagRow(tags: $tags, newTag: $newTag, onCommit: persist)

            HStack(spacing: 10) {
                actionButton("eye", "View") {
                    persist()
                    isViewing = true
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .help("See the protocol without the editing controls — for when you're running it (⇧⌘E)")

                actionButton("clock.arrow.circlepath", "Save New Version") {
                    changeNoteDraft = ""
                    showingSaveVersionPopover = true
                }
                .popover(isPresented: $showingSaveVersionPopover) {
                    saveVersionPopover
                }

                actionButton("archivebox", showingVersionHistory ? "Hide History" : "Version History") {
                    showingVersionHistory.toggle()
                }

                actionButton("calendar.badge.plus", "Schedule…") {
                    persist()
                    store.pendingScheduleProtocolID = protocolID
                    openWindow(id: "calendar")
                }

                addToProtocolMenu

                Spacer()

                actionButton("printer", "Print") {
                    persist()
                    if let currentProtocol {
                        ProtocolPrinter.print(currentProtocol)
                    }
                }

                exportMenu
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
    }

    private func actionButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                Text(label)
                    .font(theme.bodyFont(11, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.textPrimary)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.cardBackground.opacity(0.5)))
    }

    private var saveVersionPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save New Version")
                .font(theme.bodyFont(13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            TextField("What changed? (optional)", text: $changeNoteDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
            HStack {
                Spacer()
                Button("Save") {
                    persist()
                    store.saveNewVersion(for: protocolID, changeNote: changeNoteDraft)
                    showingSaveVersionPopover = false
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accentDeep)
            }
        }
        .padding(16)
    }

    // MARK: - Purpose

    private var purposeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Purpose", systemImage: "text.alignleft")
            TextEditor(text: Binding(
                get: { purpose },
                set: { purpose = $0; schedulePersist() }
            ))
            .font(theme.bodyFont(13))
            .foregroundStyle(theme.textPrimary)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 50, maxHeight: 90)
            .padding(8)
            .softCard(cornerRadius: 10)
        }
    }

    // MARK: - Buffers

    /// Optional: a protocol that doesn't need buffers just leaves this empty, and it collapses
    /// to its header plus a one-line hint.
    private var buffersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("Buffers & Solutions", systemImage: "flask")
                Text("optional")
                    .font(theme.bodyFont(10))
                    .foregroundStyle(theme.textTertiary)
                Spacer()
            }
            if buffers.isEmpty {
                emptyRow("No buffers — add one below if this protocol needs one made up beforehand.")
            } else {
                ForEach($buffers) { $buffer in
                    BufferRecipeCard(buffer: $buffer) {
                        buffers.removeAll { $0.id == buffer.id }
                    }
                }
            }
            HStack(spacing: 6) {
                bottomAddButton("Buffer") { addBuffer() }
                    .help("Add a buffer recipe")
            }
        }
        .onChange(of: buffers) { _ in schedulePersist() }
    }

    private func addBuffer() {
        buffers.append(BufferRecipe(components: [BufferComponent()]))
    }

    // MARK: - Used in

    /// Notebook entries that reference this protocol (via the entry toolbar's protocol button).
    private var usageSection: some View {
        let usages = store.usages(ofProtocol: protocolID)
        let notebookNames = Dictionary(store.notebooks.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let current = currentProtocol?.currentVersionNumber ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionHeader("Used in Notebook Entries", systemImage: "book.pages")
                if !usages.isEmpty {
                    Text("\(usages.count)")
                        .font(theme.bodyFont(10, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                }
            }
            if usages.isEmpty {
                emptyRow("Not referenced yet — in a notebook entry, click the clipboard button in the toolbar to reference this protocol.")
            } else {
                ForEach(usages) { usage in
                    Button {
                        openWindow(id: "note", value: NoteWindowTarget(noteID: usage.note.id, protocolID: protocolID, link: usage.link))
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.accentDeep)
                                Text(usage.note.title.isEmpty ? "Untitled" : usage.note.title)
                                    .font(theme.bodyFont(12, weight: .medium))
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)
                                if let notebookName = notebookNames[usage.note.notebookID] {
                                    Text(notebookName)
                                        .font(theme.bodyFont(11))
                                        .foregroundStyle(theme.textTertiary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if let version = usage.reference.version {
                                    Text(version == current ? "v\(version)" : "v\(version) · older")
                                        .font(theme.bodyFont(10, weight: .semibold))
                                        .foregroundStyle(version == current ? theme.accentDeep : .orange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill((version == current ? theme.accentDeep : Color.orange).opacity(0.12)))
                                }
                                Text(usage.note.createdAt.formatted(date: .abbreviated, time: .omitted))
                                    .font(theme.bodyFont(11))
                                    .foregroundStyle(theme.textTertiary)
                            }
                            // The name given when the reference was inserted, as a subtitle.
                            if let name = usage.reference.name {
                                Text(name)
                                    .font(theme.bodyFont(11))
                                    .italic()
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(2)
                                    .padding(.leading, 19)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .softCard(cornerRadius: 8)
                    .help("Open this entry in its own window, at the spot where it references this protocol")
                }
            }
        }
    }

    // MARK: - Add to Protocol

    /// Optional sections this protocol can add (see `ProtocolAddOn`). Ones already added show
    /// a checkmark and are disabled; they're removed from the section's own header.
    private var addToProtocolMenu: some View {
        Menu {
            ForEach(ProtocolAddOn.allCases) { addOn in
                let added = currentProtocol.map { store.protocolShows(addOn, $0) } ?? false
                Button {
                    persist()
                    store.addProtocolAddOn(addOn, to: protocolID)
                } label: {
                    Label(added ? "\(addOn.title) (added)" : addOn.title, systemImage: added ? "checkmark" : addOn.systemImage)
                }
                .disabled(added)
                .help(addOn.summary)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus.rectangle.on.rectangle")
                    .font(.system(size: 11))
                Text("Add to Protocol")
                    .font(theme.bodyFont(11, weight: .medium))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .foregroundStyle(theme.textPrimary)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.cardBackground.opacity(0.5)))
        .help("Add an optional section to this protocol, such as standard curves and primer pairs for qPCR")
    }

    /// Removes an optional section after confirming. For standard curves, primer pairs are
    /// only unlinked — they stay in the Standard Curves library.
    private func confirmRemoveAddOn(_ addOn: ProtocolAddOn) {
        let linkedCount = store.standardCurves(linkedTo: protocolID).count
        if linkedCount > 0 {
            let alert = NSAlert()
            alert.messageText = "Remove \(addOn.title) from this protocol?"
            alert.informativeText = "The \(linkedCount) primer pair\(linkedCount == 1 ? "" : "s") here will be unlinked from this protocol but not deleted — they stay in Standard Curves in the sidebar, with all their data. You can undo this with ⌘Z."
            alert.addButton(withTitle: "Remove Section")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        persist()
        store.removeProtocolAddOn(addOn, from: protocolID)
    }

    // MARK: - Standard curves / primer pairs

    /// Primer pairs (from the Standard Curves library) used with this protocol — for RT-qPCR,
    /// each pair's primers, PCR setup, and standard-curve efficiency.
    private var standardCurvesSection: some View {
        let linked = store.standardCurves(linkedTo: protocolID)
        let unlinked = store.standardCurves
            .filter { !$0.linkedProtocolIDs.contains(protocolID) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionHeader("Standard Curves & Primers", systemImage: "chart.line.downtrend.xyaxis")
                if !linked.isEmpty {
                    Text("\(linked.count)")
                        .font(theme.bodyFont(10, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer()
                if !unlinked.isEmpty {
                    Menu {
                        ForEach(unlinked) { curve in
                            Button(curve.targetGene.isEmpty ? curve.displayName : "\(curve.displayName) — \(curve.targetGene)") {
                                store.setStandardCurve(curve.id, linked: true, to: protocolID)
                            }
                        }
                    } label: {
                        Text("Link Existing")
                            .font(theme.bodyFont(11, weight: .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Add a primer pair from the Standard Curves library to this protocol")
                }
                Button {
                    let curve = store.createStandardCurve(linkedTo: protocolID)
                    openWindow(id: "standardCurve", value: curve.id)
                } label: {
                    bottomAddLabel("New Primer Pair")
                }
                .buttonStyle(.plain)
                .help("Create a primer pair for this protocol, with its primers, PCR setup and standard curves")
                Menu {
                    Button(role: .destructive) {
                        DispatchQueue.main.async { confirmRemoveAddOn(.standardCurves) }
                    } label: {
                        Label("Remove Section from Protocol…", systemImage: "minus.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundStyle(theme.textTertiary)
                .help("Section options")
            }
            if linked.isEmpty {
                emptyRow("No primer pairs yet. For qPCR, add one per primer pair: its primer sequences, PCR setup, and standard curves (paste your dilutions and Cq values — the efficiency is calculated for you). They're also kept in Standard Curves in the sidebar.")
            } else {
                ForEach(linked) { curve in
                    Button {
                        openWindow(id: "standardCurve", value: curve.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chart.line.downtrend.xyaxis")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.accentDeep)
                            Text(curve.displayName)
                                .font(theme.bodyFont(12, weight: .medium))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                            if !curve.targetGene.isEmpty {
                                Text(curve.targetGene)
                                    .font(theme.bodyFont(11))
                                    .foregroundStyle(theme.textTertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let fit = curve.latestRun?.fit {
                                EfficiencyBadge(fit: fit)
                            } else {
                                Text(curve.runs.isEmpty ? "no standard curve yet" : "can't fit")
                                    .font(theme.bodyFont(10))
                                    .foregroundStyle(theme.textTertiary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .softCard(cornerRadius: 8)
                    .help("Open this primer pair in its own window — add standard curve data, edit primers or PCR setup")
                    .contextMenu {
                        Button {
                            store.setStandardCurve(curve.id, linked: false, to: protocolID)
                        } label: {
                            Label("Remove from This Protocol", systemImage: "minus.circle")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Reagents

    private var reagentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("Materials & Reagents", systemImage: "cross.vial")
                Spacer()
            }
            if reagents.isEmpty {
                emptyRow("No materials yet")
            } else {
                // While dragging, every category is shown (empty ones too) so any of them can be
                // dropped onto. Otherwise only the categories in use — and no headings at all
                // while nothing is categorized, so an old protocol looks the way it always did.
                let showHeadings = draggedReagentID != nil || !reagents.isUncategorized
                let groups: [MaterialCategory] = draggedReagentID != nil
                    ? MaterialCategory.allCases
                    : reagents.groupedByCategory.map(\.category)
                ForEach(groups) { category in
                    VStack(alignment: .leading, spacing: 6) {
                        if showHeadings {
                            categoryHeading(category)
                        }
                        ForEach(reagents.filter { $0.category == category }) { reagent in
                            if let binding = binding(forReagent: reagent.id) {
                                reagentRow(binding)
                                    .onDrop(of: [.text], delegate: ReagentDropDelegate(target: .reagent(reagent.id), reagents: $reagents, draggedReagentID: $draggedReagentID, onFinished: persist))
                            }
                        }
                    }
                }
            }
            Menu {
                ForEach(MaterialCategory.allCases.filter { $0 != .uncategorized }) { category in
                    Button {
                        addReagent(category: category)
                    } label: {
                        Label(category.title, systemImage: category.systemImage)
                    }
                }
            } label: {
                bottomAddLabel("Material")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add a material — pick what kind it is")
        }
        .onChange(of: reagents) { _ in
            // Same as steps: no disk writes for every row a drag passes over; the drop (or
            // `watchForDragEnd`) persists once.
            guard draggedReagentID == nil else { return }
            schedulePersist()
        }
    }

    private func categoryHeading(_ category: MaterialCategory) -> some View {
        let isEmpty = !reagents.contains { $0.category == category }
        return Label(category.title, systemImage: category.systemImage)
            .font(theme.bodyFont(11, weight: .semibold))
            .foregroundStyle(theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .padding(.vertical, isEmpty ? 6 : 0)
            .padding(.horizontal, isEmpty ? 6 : 0)
            .background {
                if isEmpty {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(theme.textTertiary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .contentShape(Rectangle())
            .onDrop(of: [.text], delegate: ReagentDropDelegate(target: .category(category), reagents: $reagents, draggedReagentID: $draggedReagentID, onFinished: persist))
    }

    private func reagentRow(_ reagent: Binding<Reagent>) -> some View {
        let id = reagent.wrappedValue.id
        return ReagentRow(reagent: reagent, onDragStart: {
            draggedReagentID = id
            watchForDragEnd()
        }) {
            reagents.removeAll { $0.id == id }
        }
    }

    /// A drag dropped outside any material drop target never reaches a `performDrop`, which
    /// would leave the editor stuck showing every empty category. Once the mouse button is
    /// released, give a real drop a moment to land, then end the drag ourselves.
    private func watchForDragEnd() {
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            guard NSEvent.pressedMouseButtons == 0 else { return }
            timer.invalidate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard draggedReagentID != nil else { return }
                draggedReagentID = nil
                persist()
            }
        }
    }

    private func binding(forReagent id: UUID) -> Binding<Reagent>? {
        guard let index = reagents.firstIndex(where: { $0.id == id }) else { return nil }
        return $reagents[index]
    }

    private func addReagent(category: MaterialCategory) {
        reagents.append(Reagent(name: "", category: category))
    }

    // MARK: - Steps

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("Steps", systemImage: "list.number")
                Spacer()
            }
            if steps.isEmpty {
                emptyRow("No steps yet")
            } else {
                // Only actual procedure steps get a number (restarting under each section) —
                // notes/warnings are callouts and sections are headings.
                let numbers = steps.stepNumbers
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    StepRow(
                        step: $steps[index],
                        number: numbers[index],
                        draggedStepID: $draggedStepID,
                        onDelete: { removeStep(at: index) }
                    )
                    .onDrop(of: [.text], delegate: StepDropDelegate(targetID: step.id, steps: $steps, draggedStepID: $draggedStepID, onFinished: persist))
                }
            }
            // At the bottom, right where the next step goes, so adding several in a row
            // doesn't mean scrolling back up to the top of the list each time.
            HStack(spacing: 6) {
                bottomAddButton("Step") { addStep(kind: .step) }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .help("Add a step (⇧⌘↩)")
                bottomAddButton("Section") { addStep(kind: .section) }
                bottomAddButton("Note") { addStep(kind: .note) }
                bottomAddButton("Warning") { addStep(kind: .warning) }
                bottomAddButton("Pause Point") { addStep(kind: .pause) }
            }
            totalTimeRow
        }
        .onChange(of: steps) { _ in
            // While a drag is live, reordering is purely in-memory + animated; writing to disk
            // on every row it passes over is what made dragging feel choppy. The drop delegate
            // calls `persist()` itself exactly once when the drag actually ends.
            guard draggedStepID == nil else { return }
            schedulePersist()
        }
    }

    /// Shows the auto-summed step time and an optional manual override used when the
    /// protocol is scheduled on the calendar. `manualTotalMinutes` is canonical; the
    /// hours/minutes fields are two views onto it (same pattern as StepRow durations).
    private var totalTimeRow: some View {
        let stepSum = steps.filter { $0.kind == .step }.compactMap(\.durationMinutes).reduce(0, +)
        return HStack(spacing: 8) {
            Image(systemName: "timer")
                .font(.system(size: 11))
                .foregroundStyle(theme.accentDeep)
            Text(stepSum > 0 ? "Total from steps: \(Self.formatMinutes(stepSum))" : "No step timings yet")
                .font(theme.bodyFont(12))
                .foregroundStyle(theme.textSecondary)

            Spacer()

            Text("Override for scheduling:")
                .font(theme.bodyFont(11))
                .foregroundStyle(theme.textTertiary)
            TextField("h", text: overrideHoursText)
                .textFieldStyle(.plain)
                .font(theme.bodyFont(12))
                .multilineTextAlignment(.trailing)
                .frame(width: 26)
            Text("hr")
                .font(theme.bodyFont(11))
                .foregroundStyle(theme.textTertiary)
            TextField("m", text: overrideMinutesText)
                .textFieldStyle(.plain)
                .font(theme.bodyFont(12))
                .multilineTextAlignment(.trailing)
                .frame(width: 26)
            Text("min")
                .font(theme.bodyFont(11))
                .foregroundStyle(theme.textTertiary)
        }
        .padding(8)
        .softCard(cornerRadius: 8)
    }

    private var overrideHoursText: Binding<String> {
        Binding(
            get: {
                guard let total = manualTotalMinutes, total >= 60 else { return "" }
                return String(total / 60)
            },
            set: { newValue in
                let hours = max(0, Int(newValue.trimmingCharacters(in: .whitespaces)) ?? 0)
                let minutesPart = (manualTotalMinutes ?? 0) % 60
                let total = hours * 60 + minutesPart
                manualTotalMinutes = total == 0 ? nil : total
                schedulePersist()
            }
        )
    }

    private var overrideMinutesText: Binding<String> {
        Binding(
            get: {
                guard let total = manualTotalMinutes else { return "" }
                let minutes = total % 60
                return minutes == 0 && total < 60 ? "" : String(minutes)
            },
            set: { newValue in
                let minutes = max(0, min(59, Int(newValue.trimmingCharacters(in: .whitespaces)) ?? 0))
                let hoursPart = (manualTotalMinutes ?? 0) / 60
                let total = hoursPart * 60 + minutes
                manualTotalMinutes = total == 0 ? nil : total
                schedulePersist()
            }
        )
    }

    static func formatMinutes(_ total: Int) -> String {
        DurationText.format(total)
    }

    private func addStep(kind: StepKind = .step) {
        steps.append(ProtocolStep(text: "", kind: kind))
        persist()
    }

    private func removeStep(at index: Int) {
        guard steps.indices.contains(index) else { return }
        steps.remove(at: index)
        persist()
    }

    // MARK: - Version history

    private var versionHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Version History", systemImage: "archivebox")
            let versions = (currentProtocol?.versions ?? []).sorted { $0.versionNumber > $1.versionNumber }
            if versions.isEmpty {
                emptyRow("No saved versions yet — use \"Save New Version\" to start tracking history.")
            } else {
                ForEach(versions) { version in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("v\(version.versionNumber) — \(version.savedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(theme.bodyFont(12, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            if !version.changeNote.isEmpty {
                                Text(version.changeNote)
                                    .font(theme.bodyFont(11))
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                        Spacer()
                        Button("Restore") {
                            versionPendingRestore = version
                        }
                        .buttonStyle(.plain)
                        .font(theme.bodyFont(11, weight: .medium))
                        .foregroundStyle(theme.accentDeep)
                    }
                    .padding(10)
                    .softCard(cornerRadius: 10)
                }
            }
        }
    }

    // MARK: - Shared row helpers

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(theme.accentDeep)
                .font(.system(size: 12))
            Text(title)
                .font(theme.bodyFont(13, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
        }
    }

    private func bottomAddLabel(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(theme.accentDeep)
            Text(title)
                .font(theme.bodyFont(11, weight: .medium))
                .foregroundStyle(theme.textPrimary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.cardBackground.opacity(0.5)))
    }

    private func bottomAddButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            bottomAddLabel(title)
        }
        .buttonStyle(.plain)
    }

    private func addButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 14))
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.accentDeep)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(theme.bodyFont(12))
            .foregroundStyle(theme.textTertiary)
            .padding(.vertical, 4)
    }

    // MARK: - Persistence

    private func loadFromProtocol() {
        loadFromProtocol(protocolID)
    }

    private func loadFromProtocol(_ id: UUID) {
        guard let currentProtocol = store.protocols.first(where: { $0.id == id }) else { return }
        loadedProtocolID = currentProtocol.id
        name = currentProtocol.name
        purpose = currentProtocol.purpose
        buffers = currentProtocol.buffers
        reagents = currentProtocol.reagents
        steps = currentProtocol.steps
        tags = currentProtocol.tags
        manualTotalMinutes = currentProtocol.manualTotalMinutes
    }

    /// Typing used to write to the store on every keystroke. Each write republishes the whole
    /// store, so every open window — this editor included, with every step and buffer card —
    /// rebuilt itself, and data.json was re-encoded and rewritten, all per character. On a long
    /// protocol that pinned the CPU while typing. Now keystrokes only update this view's own
    /// state, and the write happens once typing pauses. Anything that reads the protocol from
    /// the store (View mode, print, export, versions, scheduling, switching protocols, leaving
    /// the editor, quitting) calls `persist()` first, which flushes immediately.
    private func schedulePersist() {
        pendingPersist?.cancel()
        let item = DispatchWorkItem { persist() }
        pendingPersist = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.typingSaveDelay, execute: item)
    }

    private func cancelPendingPersist() {
        pendingPersist?.cancel()
        pendingPersist = nil
    }

    /// Writes the editor's fields to the store now (and drops any pending delayed write).
    private func persist() {
        cancelPendingPersist()
        // Only ever write the fields back into the protocol they were loaded from.
        guard let loadedProtocolID,
              var updated = store.protocols.first(where: { $0.id == loadedProtocolID }) else { return }
        // Nothing actually changed (e.g. a text box committing on focus loss) — don't re-save.
        guard updated.name != name
            || updated.purpose != purpose
            || updated.buffers != buffers
            || updated.reagents != reagents
            || updated.steps != steps
            || updated.tags != tags
            || updated.manualTotalMinutes != manualTotalMinutes else { return }
        updated.name = name
        updated.purpose = purpose
        updated.buffers = buffers
        updated.reagents = reagents
        updated.steps = steps
        updated.tags = tags
        updated.manualTotalMinutes = manualTotalMinutes
        store.updateProtocolDraft(updated)
    }

    // MARK: - Export

    private enum ExportFormat {
        case pdf, markdown, cazzy

        var contentType: UTType {
            switch self {
            case .pdf: return .pdf
            case .markdown: return UTType(filenameExtension: "md") ?? .plainText
            case .cazzy: return UTType(filenameExtension: ProtocolPackage.fileExtension) ?? .json
            }
        }
    }

    private var exportMenu: some View {
        Menu {
            Button("PDF…") { exportProtocolFile(as: .pdf) }
                .help("Looks like View mode — for printing, emailing, or reading anywhere")
            Button("Markdown…") { exportProtocolFile(as: .markdown) }
                .help("Plain text with formatting marks — opens in any text editor")
            Divider()
            Button("Cazzy Protocol File…") { exportProtocolFile(as: .cazzy) }
                .help("For sharing with another Cazzy user — double-click it to open in Cazzy")
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11))
                Text("Export")
                    .font(theme.bodyFont(11, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .foregroundStyle(theme.textPrimary)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.cardBackground.opacity(0.5)))
    }

    private func exportProtocolFile(as format: ExportFormat) {
        persist()
        guard let currentProtocol else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        var fileName = currentProtocol.name.isEmpty ? "Untitled Protocol" : currentProtocol.name
        if currentProtocol.currentVersionNumber > 0 && format != .cazzy {
            fileName += " v\(currentProtocol.currentVersionNumber)"
        }
        panel.nameFieldStringValue = fileName.replacingOccurrences(of: "/", with: "-")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                switch format {
                case .cazzy:
                    try store.exportProtocol(currentProtocol, to: url)
                case .markdown:
                    try currentProtocol.markdownBody.write(to: url, atomically: true, encoding: .utf8)
                case .pdf:
                    try ProtocolPDFRenderer.pdfData(for: currentProtocol).write(to: url, options: .atomic)
                }
            } catch {
                exportErrorMessage = error.localizedDescription
            }
        }
    }
}

private struct ReagentRow: View {
    @EnvironmentObject var theme: ThemeStore
    @Binding var reagent: Reagent
    let onDragStart: () -> Void
    let onDelete: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundStyle(theme.textSecondary)
                .help("Drag to reorder, or onto another category to move it there")
                .onDrag {
                    onDragStart()
                    return NSItemProvider(object: reagent.id.uuidString as NSString)
                }
            Menu {
                Picker("Category", selection: $reagent.category) {
                    ForEach(MaterialCategory.allCases) { category in
                        Label(category.title, systemImage: category.systemImage).tag(category)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: reagent.category.systemImage)
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(reagent.category == .uncategorized ? theme.textTertiary : theme.accentDeep)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Category: \(reagent.category.title) — click to change")
            TextField("Name", text: $reagent.name)
                .textFieldStyle(.plain)
                .font(theme.bodyFont(12, weight: .medium))
                .frame(minWidth: 100)
            TextField("Amount", text: $reagent.amount)
                .textFieldStyle(.plain)
                .font(theme.bodyFont(12))
                .frame(width: 60)
            TextField("Unit", text: $reagent.unit)
                .textFieldStyle(.plain)
                .font(theme.bodyFont(12))
                .frame(width: 50)
            TextField("Notes", text: $reagent.notes)
                .textFieldStyle(.plain)
                .font(theme.bodyFont(11))
                .foregroundStyle(theme.textSecondary)

            if isHovering {
                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(8)
        .softCard(cornerRadius: 8)
        .onHover { isHovering = $0 }
    }
}

private struct StepRow: View {
    @EnvironmentObject var theme: ThemeStore
    @Binding var step: ProtocolStep
    let number: Int
    @Binding var draggedStepID: UUID?
    let onDelete: () -> Void
    @State private var showingDilutionCalculator = false

    /// `step.durationMinutes` is the canonical storage; hours and minutes are just two views
    /// onto the same total, so "1 hr 30 min" and "90 min" are the same underlying value.
    private var hoursText: Binding<String> {
        Binding(
            get: {
                guard let total = step.durationMinutes, total >= 60 else { return "" }
                return String(total / 60)
            },
            set: { newValue in
                let hours = max(0, Int(newValue.trimmingCharacters(in: .whitespaces)) ?? 0)
                let minutesPart = (step.durationMinutes ?? 0) % 60
                let total = hours * 60 + minutesPart
                step.durationMinutes = total == 0 ? nil : total
            }
        )
    }

    private var minutesText: Binding<String> {
        Binding(
            get: {
                guard let total = step.durationMinutes else { return "" }
                let minutes = total % 60
                return minutes == 0 && total < 60 ? "" : String(minutes)
            },
            set: { newValue in
                let minutes = max(0, min(59, Int(newValue.trimmingCharacters(in: .whitespaces)) ?? 0))
                let hoursPart = (step.durationMinutes ?? 0) / 60
                let total = hoursPart * 60 + minutes
                step.durationMinutes = total == 0 ? nil : total
            }
        )
    }

    private var temperatureText: Binding<String> {
        Binding(
            get: { step.temperatureCelsius.map { String(format: "%g", $0) } ?? "" },
            set: { step.temperatureCelsius = Double($0.trimmingCharacters(in: .whitespaces)) }
        )
    }

    /// The color this row should stand out in — fixed semantic colors rather than the app
    /// theme, deliberately, so a warning still reads as a warning no matter which Cazzy theme
    /// is active (the same reasoning the print view uses for staying black-on-white).
    private var accentColor: Color? {
        switch step.kind {
        case .note: return .blue
        case .warning: return .orange
        case .pause: return .teal
        case .section: return nil
        case .step:
            switch step.importance {
            case .critical: return .red
            case .important: return .orange
            case .normal: return nil
            }
        }
    }

    private var calloutLabel: String? {
        switch step.kind {
        case .step, .section: return nil
        case .note: return "NOTE"
        case .warning: return "WARNING"
        case .pause: return "PAUSE POINT — safe to stop here"
        }
    }

    private var importanceIcon: String {
        switch step.importance {
        case .normal: return "flag"
        case .important: return "flag.fill"
        case .critical: return "exclamationmark.triangle.fill"
        }
    }

    @ViewBuilder
    private var kindBadge: some View {
        switch step.kind {
        case .step:
            Text("\(number)")
                .font(theme.bodyFont(12, weight: .bold))
                .foregroundStyle(accentColor ?? theme.accentDeep)
                .frame(width: 18, height: 18)
                .background(Circle().fill((accentColor ?? theme.secondaryAccent).opacity(0.25)))
        case .note:
            Image(systemName: "note.text")
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.blue))
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.orange))
        case .pause:
            Image(systemName: "pause.fill")
                .font(.system(size: 9))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.teal))
        case .section:
            Image(systemName: "text.badge.plus")
                .font(.system(size: 10))
                .foregroundStyle(theme.accentDeep)
                .frame(width: 18, height: 18)
                .background(Circle().fill(theme.secondaryAccent.opacity(0.25)))
        }
    }

    var body: some View {
        Group {
            if step.kind == .section {
                sectionBody
            } else {
                stepBody
            }
        }
        .sheet(isPresented: $showingDilutionCalculator) {
            DilutionCalculatorSheet { step.table = $0 }
                .environmentObject(theme)
        }
    }

    private var dragHandle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 10))
            .foregroundStyle(theme.textSecondary)
            .help("Drag to reorder")
            .onDrag {
                draggedStepID = step.id
                return NSItemProvider(object: step.id.uuidString as NSString)
            }
    }

    private var kindMenu: some View {
        Menu {
            ForEach(StepKind.allCases, id: \.self) { kind in
                Button(kind.label) { step.kind = kind }
            }
        } label: {
            kindBadge
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Change type: Section, Step, Note, Warning, or Pause Point")
    }

    /// A heading that groups the steps below it — no card, just a title and a rule, so it reads
    /// as structure rather than as one more step.
    private var sectionBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                dragHandle
                kindMenu
                TextField("Section title (e.g. Day 1 — Cell prep)", text: $step.text)
                    .textFieldStyle(.plain)
                    .font(theme.displayFont(16))
                    .foregroundStyle(theme.textPrimary)
                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.textSecondary)
            }
            Rectangle()
                .fill(theme.accentDeep.opacity(0.4))
                .frame(height: 1.5)
        }
        .padding(.top, 10)
        .padding(.horizontal, 10)
        .padding(.bottom, 2)
    }

    private var stepBody: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 6) {
                dragHandle
                kindMenu
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                if let calloutLabel {
                    Text(calloutLabel)
                        .font(theme.bodyFont(10, weight: .heavy))
                        .foregroundStyle(accentColor ?? theme.textSecondary)
                        .tracking(0.5)
                }

                TextField(
                    step.kind == .step ? "Describe this step"
                        : step.kind == .pause ? "How to store things until you continue (e.g. lysates at −80 °C for up to a month)"
                        : "\(step.kind.label) text",
                    text: $step.text,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(step.kind == .step ? theme.bodyFont(13) : theme.bodyFont(13, weight: .semibold))
                .lineLimit(1...4)

                if step.kind == .step {
                    // Each number box is wide enough for its longest sensible value ("90" min,
                    // "-80" °C) and the groups are fixedSize, so neither the numbers nor their
                    // units can be squeezed on top of each other. Notes get their own line below.
                    HStack(spacing: 14) {
                        HStack(spacing: 4) {
                            Image(systemName: "clock")
                                .font(.system(size: 10))
                            TextField("0", text: hoursText)
                                .textFieldStyle(.plain)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 22)
                            Text("hr")
                                .foregroundStyle(theme.textTertiary)
                            TextField("0", text: minutesText)
                                .textFieldStyle(.plain)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 22)
                                .padding(.leading, 4)
                            Text("min")
                                .foregroundStyle(theme.textTertiary)
                        }
                        .fixedSize()
                        HStack(spacing: 4) {
                            Image(systemName: "thermometer.medium")
                                .font(.system(size: 10))
                            TextField("0", text: temperatureText)
                                .textFieldStyle(.plain)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 36)
                            Text("°C")
                                .foregroundStyle(theme.textTertiary)
                        }
                        .fixedSize()

                        Spacer(minLength: 0)

                        Menu {
                            ForEach(StepImportance.allCases, id: \.self) { level in
                                Button(level.label) { step.importance = level }
                            }
                        } label: {
                            Image(systemName: importanceIcon)
                                .foregroundStyle(accentColor ?? theme.textTertiary)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Mark importance: Normal, Important, or Critical")

                        Menu {
                            Button {
                                step.table = .blank()
                            } label: {
                                Label(step.table == nil ? "Add Table" : "Replace with Blank Table", systemImage: "tablecells")
                            }
                            Button {
                                showingDilutionCalculator = true
                            } label: {
                                Label("Dilution Calculator…", systemImage: "drop.triangle")
                            }
                            Divider()
                            Button {
                                step.dilution = step.dilution ?? LiveDilution()
                            } label: {
                                Label("Live Dilution Calculator (use in View mode)", systemImage: "function")
                            }
                            .disabled(step.dilution != nil)
                        } label: {
                            Image(systemName: "tablecells")
                                .foregroundStyle(step.table == nil && step.dilution == nil ? theme.textTertiary : theme.accentDeep)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Add a table or a calculated dilution to this step")
                    }
                    .font(theme.bodyFont(11))
                    .foregroundStyle(theme.textSecondary)

                    TextField("Notes", text: $step.notes, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(theme.bodyFont(11))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1...4)

                    if step.table != nil {
                        StepTableEditor(
                            table: Binding(
                                get: { step.table ?? .blank() },
                                set: { step.table = $0 }
                            ),
                            onRemove: { step.table = nil }
                        )
                    }

                    if step.dilution != nil {
                        LiveDilutionEditor(
                            dilution: Binding(
                                get: { step.dilution ?? LiveDilution() },
                                set: { step.dilution = $0 }
                            ),
                            onRemove: { step.dilution = nil }
                        )
                    }
                }
            }

            Spacer()

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.textSecondary)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(accentColor?.opacity(0.12) ?? theme.cardBackground)
                .shadow(color: theme.accentDeep.opacity(0.08), radius: 8, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accentColor?.opacity(0.6) ?? Color.clear, lineWidth: accentColor != nil ? 1.5 : 0)
        )
    }
}

/// Live-reorders `steps` as a dragged row passes over another row's drop target, using the
/// drag handle icon in `StepRow` as the sole drag-initiator so the row's text fields stay
/// normally clickable/editable.
private struct StepDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var steps: [ProtocolStep]
    @Binding var draggedStepID: UUID?
    let onFinished: () -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedStepID,
              draggedStepID != targetID,
              let fromIndex = steps.firstIndex(where: { $0.id == draggedStepID }),
              let toIndex = steps.firstIndex(where: { $0.id == targetID }) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            steps.move(
                fromOffsets: IndexSet(integer: fromIndex),
                toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
            )
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedStepID = nil
        onFinished()
        return true
    }
}

/// Moves the dragged material live as it passes over a drop target: over another material it
/// takes that material's place (and category); over a category heading it joins the end of
/// that category. Like `StepDropDelegate`, only the drag handle starts a drag.
private struct ReagentDropDelegate: DropDelegate {
    enum Target {
        case reagent(UUID)
        case category(MaterialCategory)
    }

    let target: Target
    @Binding var reagents: [Reagent]
    @Binding var draggedReagentID: UUID?
    let onFinished: () -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedReagentID,
              let fromIndex = reagents.firstIndex(where: { $0.id == draggedReagentID }) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            switch target {
            case .reagent(let targetID):
                guard targetID != draggedReagentID,
                      let toIndex = reagents.firstIndex(where: { $0.id == targetID }) else { return }
                reagents[fromIndex].category = reagents[toIndex].category
                reagents.move(
                    fromOffsets: IndexSet(integer: fromIndex),
                    toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
                )
            case .category(let category):
                guard reagents[fromIndex].category != category else { return }
                var moved = reagents.remove(at: fromIndex)
                moved.category = category
                let insertAt = reagents.lastIndex(where: { $0.category == category }).map { $0 + 1 } ?? reagents.endIndex
                reagents.insert(moved, at: insertAt)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedReagentID = nil
        onFinished()
        return true
    }
}
