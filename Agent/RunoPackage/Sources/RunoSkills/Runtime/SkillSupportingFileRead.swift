import Foundation
import RunoDomain
import LanguageModelCore

package struct SkillSupportingFileRead: Sendable, Hashable {
    static let defaultCharactersPerRead = 16_384
    static let maximumCharactersPerRead = 32_768

    let relativePath: String
    let content: String
    let characterOffset: Int
    let nextCharacterOffset: Int?
    let totalCharacters: Int
    let byteCount: Int
    let contentSHA256: String

    var jsonValue: JSONValue {
        .object([
            "relativePath": .string(relativePath),
            "content": .string(content),
            "characterOffset": .integer(Int64(characterOffset)),
            "nextCharacterOffset": nextCharacterOffset.map { .integer(Int64($0)) } ?? .null,
            "totalCharacters": .integer(Int64(totalCharacters)),
            "byteCount": .integer(Int64(byteCount)),
            "contentSHA256": .string(contentSHA256),
            "truncated": .bool(nextCharacterOffset != nil),
        ])
    }

    static func make(
        relativePath: String,
        data: Data,
        characterOffset: Int,
        maxCharacters: Int
    ) throws -> SkillSupportingFileRead {
        guard let text = String(data: data, encoding: .utf8) else {
            throw AgentError.invalidToolCall("Skill supporting file is not valid UTF-8: \(relativePath)")
        }
        let totalCharacters = text.count
        let endOffset = try pageEnd(offset: characterOffset, limit: maxCharacters, total: totalCharacters)
        let start = text.index(text.startIndex, offsetBy: characterOffset)
        let end = text.index(text.startIndex, offsetBy: endOffset)
        let content = String(text[start..<end])
        let next = endOffset < totalCharacters ? endOffset : nil

        return SkillSupportingFileRead(
            relativePath: relativePath,
            content: content,
            characterOffset: characterOffset,
            nextCharacterOffset: next,
            totalCharacters: totalCharacters,
            byteCount: data.count,
            contentSHA256: SHA256HexDigest.digest(data)
        )
    }

    private static func pageEnd(offset characterOffset: Int, limit maxCharacters: Int,
                                total totalCharacters: Int) throws -> Int {
        guard characterOffset >= 0 else {
            throw AgentError.invalidToolCall("character_offset must be >= 0")
        }
        guard (1...maximumCharactersPerRead).contains(maxCharacters) else {
            throw AgentError.invalidToolCall(
                "max_characters must be between 1 and \(maximumCharactersPerRead)"
            )
        }

        guard characterOffset <= totalCharacters else {
            throw AgentError.invalidToolCall(
                "character_offset \(characterOffset) exceeds file length \(totalCharacters)"
            )
        }

        return characterOffset + min(totalCharacters - characterOffset, maxCharacters)
    }

    /// A partial page can prove range consistency, but cannot reconstruct the full file digest.
    static func matchesPage(_ output: [String: JSONValue], input: SkillReadFileToolCallArguments,
                            content: String, digest: String) -> Bool {
        let offset = input.characterOffset
        guard let total = output["totalCharacters"]?.intValue,
              let bytes = output["byteCount"]?.intValue,
              (0...SkillLocalFileLimits.maximumSkillFileBytes).contains(bytes),
              total <= bytes,
              let end = try? pageEnd(offset: offset, limit: input.maxCharacters, total: total),
              output["characterOffset"] == .integer(Int64(offset)),
              output["truncated"] == .bool(end < total),
              output["nextCharacterOffset"] == (end < total ? .integer(Int64(end)) : .null),
              let body = output["content"]?.stringValue,
              body.utf8.elementsEqual(content.utf8),
              body.count == end - offset,
              bytes - body.utf8.count >= total - body.count,
              digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return false }
        if offset == 0, end == total {
            return bytes == body.utf8.count && SHA256HexDigest.digest(Data(body.utf8)) == digest
        }
        return true
    }
}
