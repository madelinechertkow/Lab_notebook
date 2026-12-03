import Foundation

/// A named folder inside the archive. Archived notes and archived notebooks can each be
/// filed into one (via `archiveFolderID`); deleting a folder never deletes what's in it —
/// those items just go back to being loose in the archive.
struct ArchiveFolder: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String

    enum CodingKeys: String, CodingKey {
        case id, name
    }

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Folder"
    }
}
