import Foundation
import Runo

/// One private directory per request. A second name for the same file lets
/// the next process distinguish our write from an unrelated equal copy.
struct NoteFile {
    let url: URL
    private var origin: URL { url.deletingLastPathComponent().appendingPathComponent(".note-origin") }

    func create(_ text: String) throws {
        do {
            try Data(text.utf8).write(to: origin, options: .withoutOverwriting)
        } catch {
            // Publication was never attempted. Never interpret an existing origin as our work.
            throw EffectFailure.definiteFailure(operation: "note.create", cause: "Cannot stage note.")
        }
        do {
            try FileManager.default.linkItem(at: origin, to: url)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            // This call created the private origin and did not publish a link.
            do { try FileManager.default.removeItem(at: origin) }
            catch {
                throw EffectFailure.definiteFailure(operation: "note.create",
                    cause: "Destination already exists. Could not remove the staged note.")
            }
            throw EffectFailure.definiteFailure(operation: "note.create", cause: "Destination already exists.")
        }
    }

    func matches(_ text: String) throws -> Bool {
        let expected = Data(text.utf8)
        let files = FileManager.default
        let original = try files.attributesOfItem(atPath: origin.path)
        let current = try files.attributesOfItem(atPath: url.path)
        guard original[.type] as? FileAttributeType == .typeRegular,
              current[.type] as? FileAttributeType == .typeRegular,
              let device = original[.systemNumber] as? NSNumber,
              let inode = original[.systemFileNumber] as? NSNumber,
              current[.systemNumber] as? NSNumber == device,
              current[.systemFileNumber] as? NSNumber == inode,
              current[.size] as? NSNumber == NSNumber(value: expected.count) else { return false }
        return try Data(contentsOf: url) == expected
    }
}
