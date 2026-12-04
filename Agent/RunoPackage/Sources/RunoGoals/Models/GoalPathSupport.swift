import Foundation

public enum GoalPath: Sendable {
    public static func sanitized(_ raw: String) -> String {
        let trimmed = raw.trimmedForRunoGoal
        guard !trimmed.isEmpty else { return "default" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ."))
        let mapped = trimmed.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let output = String(mapped)
            .replacingOccurrences(of: " ", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return output.isEmpty ? "default" : output
    }
}

public extension String {
    var trimmedForRunoGoal: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var nonEmptyForRunoGoal: String? {
        let trimmed = trimmedForRunoGoal
        return trimmed.isEmpty ? nil : trimmed
    }
}
