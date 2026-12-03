import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: NoteStore
    @EnvironmentObject var theme: ThemeStore
    @State private var sidebarSelection: SidebarItem? = .all
    @State private var selectedNoteID: UUID?
    @State private var selectedProtocolID: UUID?
    @State private var selectedPlateMapID: UUID?
    @State private var selectedLadderID: UUID?
    @State private var selectedCurveID: UUID?
    @State private var selectedPaperEntryID: PaperEntry.ID?
    @State private var splitViewVisibility: NavigationSplitViewVisibility = .all
    @State private var noteSearchText: String = ""

    var body: some View {
        NavigationSplitView(columnVisibility: $splitViewVisibility) {
            SidebarView(selection: $sidebarSelection)
                .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } content: {
            if sidebarSelection == .protocols {
                ProtocolListView(selectedProtocolID: $selectedProtocolID)
                    .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            } else if sidebarSelection == .plateMaps {
                PlateMapListView(selectedPlateMapID: $selectedPlateMapID)
                    .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            } else if sidebarSelection == .gelMaps {
                GelLadderListView(selectedLadderID: $selectedLadderID)
                    .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            } else if sidebarSelection == .standardCurves {
                StandardCurveListView(selectedCurveID: $selectedCurveID)
                    .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            } else if sidebarSelection == .paperTracker {
                PaperTrackerView(selectedEntryID: $selectedPaperEntryID)
                    .navigationSplitViewColumnWidth(min: 700, ideal: 900)
            } else {
                NoteListView(sidebarSelection: sidebarSelection, selectedNoteID: $selectedNoteID, searchText: $noteSearchText)
                    .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            }
        } detail: {
            if sidebarSelection == .protocols {
                if let selectedProtocolID, store.protocols.contains(where: { $0.id == selectedProtocolID }) {
                    // Not re-created per protocol (that would drop you out of View mode on every
                    // switch); ProtocolEditorView saves only into the protocol it loaded instead.
                    ProtocolEditorView(protocolID: selectedProtocolID)
                } else {
                    EmptyStateView()
                }
            } else if sidebarSelection == .plateMaps {
                if let selectedPlateMapID, store.plateMapTemplates.contains(where: { $0.id == selectedPlateMapID }) {
                    // Fresh editor per template, for the same reason as EditorView below.
                    PlateMapEditorView(plateMapID: selectedPlateMapID)
                        .id(selectedPlateMapID)
                } else {
                    EmptyStateView()
                }
            } else if sidebarSelection == .gelMaps {
                if let selectedLadderID, store.gelLadderPresets.contains(where: { $0.id == selectedLadderID }) {
                    GelLadderEditorView(ladderID: selectedLadderID)
                        .id(selectedLadderID)
                } else {
                    EmptyStateView()
                }
            } else if sidebarSelection == .standardCurves {
                if let selectedCurveID, store.standardCurves.contains(where: { $0.id == selectedCurveID }) {
                    StandardCurveEditorView(curveID: selectedCurveID)
                        .id(selectedCurveID)
                } else {
                    EmptyStateView()
                }
            } else if sidebarSelection == .paperTracker {
                if let selectedPaperEntryID, store.paperEntries.contains(where: { $0.id == selectedPaperEntryID }) {
                    // Same fix as EditorView below: force a fresh instance per entry so its
                    // local @State (newTag, isFetchingMetadata, fetchErrorMessage) can't leak
                    // from one paper entry into another when switching quickly.
                    PaperDetailPanel(entryID: selectedPaperEntryID)
                        .id(selectedPaperEntryID)
                } else {
                    EmptyStateView()
                }
            } else if let selectedNoteID, store.notes.contains(where: { $0.id == selectedNoteID }) {
                // .id() forces SwiftUI to tear down and recreate EditorView per note, rather
                // than reusing one instance and patching its @State via onChange(of: noteID) —
                // under quick switching that patch-in-place reload could lag behind, leaving
                // the previous note's title/content on screen (and then saving it onto the
                // newly-selected note when the user kept typing).
                EditorView(noteID: selectedNoteID)
                    .id(selectedNoteID)
            } else {
                EmptyStateView()
            }
        }
        .tint(theme.accentDeep)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SaveToolbarButton() }
        }
        .onChange(of: sidebarSelection) { newValue in
            selectedNoteID = nil
            selectedProtocolID = nil
            selectedPlateMapID = nil
            selectedLadderID = nil
            selectedCurveID = nil
            selectedPaperEntryID = nil
            splitViewVisibility = newValue == .paperTracker ? .doubleColumn : .all
        }
        .onChange(of: store.labModeFilter) { _ in
            if case .notebook(let id) = sidebarSelection,
               !store.visibleNotebooks().contains(where: { $0.id == id }) {
                sidebarSelection = .all
            }
        }
        .onReceive(store.$pendingOpenNoteID) { noteID in
            // The calendar window asks the main window to show a note this way.
            guard let noteID, let note = store.notes.first(where: { $0.id == noteID }) else { return }
            store.pendingOpenNoteID = nil
            sidebarSelection = store.visibleNotebooks().contains(where: { $0.id == note.notebookID })
                ? .notebook(note.notebookID)
                : .all
            // The selection onChange above clears the note id, so set it after this turn.
            DispatchQueue.main.async {
                selectedNoteID = noteID
            }
        }
        .onReceive(store.$pendingImportProtocolURL) { url in
            // Opening a .cazzyprotocol file: switch to Protocols, where the list view imports it.
            guard url != nil, sidebarSelection != .protocols else { return }
            sidebarSelection = .protocols
        }
        .onReceive(store.$pendingOpenProtocolID) { protocolID in
            // A protocol reference clicked in a notebook entry.
            guard let protocolID, store.protocols.contains(where: { $0.id == protocolID }) else { return }
            store.pendingOpenProtocolID = nil
            sidebarSelection = .protocols
            DispatchQueue.main.async {
                selectedProtocolID = protocolID
            }
        }
        .alert(
            "Couldn't Load Your Notebook Data",
            isPresented: Binding(
                get: { store.dataRecoveryNotice != nil },
                set: { if !$0 { store.dismissDataRecoveryNotice() } }
            )
        ) {
            Button("OK") { store.dismissDataRecoveryNotice() }
        } message: {
            Text(store.dataRecoveryNotice ?? "")
        }
    }
}
