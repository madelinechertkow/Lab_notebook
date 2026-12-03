import Foundation

extension NoteStore {
    /// Folders sorted by name, the order every menu and list shows them in.
    func sortedArchiveFolders() -> [ArchiveFolder] {
        archiveFolders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    func createArchiveFolder(named name: String) -> ArchiveFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = ArchiveFolder(name: trimmed.isEmpty ? "New Folder" : trimmed)
        archiveFolders.append(folder)
        save()
        return folder
    }

    func renameArchiveFolder(_ folder: ArchiveFolder, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = archiveFolders.firstIndex(where: { $0.id == folder.id }) else { return }
        archiveFolders[index].name = trimmed
        save()
    }

    /// Removes the folder only — everything filed in it stays archived, just unfiled.
    func deleteArchiveFolder(_ folder: ArchiveFolder) {
        for index in notes.indices where notes[index].archiveFolderID == folder.id {
            notes[index].archiveFolderID = nil
        }
        for index in notebooks.indices where notebooks[index].archiveFolderID == folder.id {
            notebooks[index].archiveFolderID = nil
        }
        archiveFolders.removeAll { $0.id == folder.id }
        save()
    }

    /// Archives the note (if it isn't already) and files it in `folderID` (nil = no folder).
    func archiveNote(_ note: Note, into folderID: UUID?) {
        guard let index = notes.firstIndex(where: { $0.id == note.id }) else { return }
        notes[index].isArchived = true
        notes[index].archiveFolderID = folderID
        save()
    }

    /// Archives the notebook (if it isn't already) and files it in `folderID`. Same
    /// "keep one active notebook" rule as archiveNotebook(_:).
    @discardableResult
    func archiveNotebook(_ notebook: Notebook, into folderID: UUID?) -> Bool {
        guard let index = notebooks.firstIndex(where: { $0.id == notebook.id }) else { return false }
        if !notebooks[index].isArchived {
            guard notebooks.filter({ !$0.isArchived }).count > 1 else { return false }
            notebooks[index].isArchived = true
        }
        notebooks[index].archiveFolderID = folderID
        save()
        return true
    }

    /// Archived notebooks, grouped: those with no folder (or a folder that no longer exists).
    func unfiledArchivedNotebooks() -> [Notebook] {
        let folderIDs = Set(archiveFolders.map(\.id))
        return archivedNotebooks().filter { $0.archiveFolderID.map { !folderIDs.contains($0) } ?? true }
    }

    func archivedNotebooks(inFolder folderID: UUID) -> [Notebook] {
        archivedNotebooks().filter { $0.archiveFolderID == folderID }
    }
}
