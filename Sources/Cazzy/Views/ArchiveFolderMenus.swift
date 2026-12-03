import SwiftUI
import AppKit

/// Asks for a folder name with an AppKit alert. NSAlert rather than a SwiftUI sheet for the
/// same reason as the delete confirmations: these are triggered from right-click menus, and
/// a SwiftUI presentation races with the menu's own dismissal there.
@MainActor
func promptForArchiveFolderName(title: String, confirmTitle: String, initial: String = "") -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = "Archive folders only organize the archive — nothing in them is deleted if the folder is."
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = initial
    field.placeholderString = "Folder name"
    alert.accessoryView = field
    alert.addButton(withTitle: confirmTitle)
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
}

/// Menu items listing every archive folder plus "New Folder…", used both for "Archive To"
/// (on active items) and "Move to Folder" (on archived ones). `current` gets a checkmark.
struct ArchiveFolderPickerItems: View {
    @EnvironmentObject var store: NoteStore
    let current: UUID?
    /// Whether to show the "No Folder" choice (pointless when the item has no folder yet).
    var includeNoFolder: Bool = true
    let choose: (UUID?) -> Void

    var body: some View {
        if includeNoFolder {
            Button {
                choose(nil)
            } label: {
                if current == nil {
                    Label("No Folder", systemImage: "checkmark")
                } else {
                    Text("No Folder")
                }
            }
            Divider()
        }
        ForEach(store.sortedArchiveFolders()) { folder in
            Button {
                choose(folder.id)
            } label: {
                if folder.id == current {
                    Label(folder.name, systemImage: "checkmark")
                } else {
                    Text(folder.name)
                }
            }
        }
        if !store.archiveFolders.isEmpty { Divider() }
        Button("New Folder…") {
            // Let the menu finish closing before the modal alert opens.
            DispatchQueue.main.async {
                guard let name = promptForArchiveFolderName(title: "New Archive Folder", confirmTitle: "Create") else { return }
                choose(store.createArchiveFolder(named: name).id)
            }
        }
    }
}

/// Right-click menu for an archive folder's header row.
struct ArchiveFolderHeaderMenu: View {
    @EnvironmentObject var store: NoteStore
    let folder: ArchiveFolder

    var body: some View {
        Button {
            DispatchQueue.main.async {
                guard let name = promptForArchiveFolderName(title: "Rename \"\(folder.name)\"", confirmTitle: "Rename", initial: folder.name) else { return }
                store.renameArchiveFolder(folder, to: name)
            }
        } label: {
            Label("Rename Folder…", systemImage: "pencil")
        }
        Button(role: .destructive) {
            DispatchQueue.main.async { confirmDelete() }
        } label: {
            Label("Delete Folder…", systemImage: "folder.badge.minus")
        }
    }

    private func confirmDelete() {
        let alert = NSAlert()
        alert.messageText = "Delete the folder \"\(folder.name)\"?"
        alert.informativeText = "Only the folder is removed. Everything in it stays in the archive, just not in a folder. You can undo this with ⌘Z."
        alert.alertStyle = .warning
        let deleteButton = alert.addButton(withTitle: "Delete Folder")
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.deleteArchiveFolder(folder)
    }
}

/// The label for a folder's header row: folder icon, name, and how many items it holds.
struct ArchiveFolderLabel: View {
    @EnvironmentObject var theme: ThemeStore
    let folder: ArchiveFolder
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
            Text(folder.name)
                .font(theme.bodyFont(13, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
            Text("\(count)")
                .font(theme.bodyFont(11))
                .foregroundStyle(theme.textTertiary)
        }
        .contentShape(Rectangle())
    }
}
