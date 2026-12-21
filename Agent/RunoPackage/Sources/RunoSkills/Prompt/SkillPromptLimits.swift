import RunoDomain

public enum SkillPromptLimits {
  /// Mobile-first bound. Full SKILL.md bodies are never part of this budget.
  public static let maximumSelectedSkills = 64
  /// Includes the rendered catalog heading, rows, and separators, not the surrounding prompt.
  public static let maximumCatalogUTF8Bytes = 12 * 1_024

  static func validateCount(_ count: Int) throws {
    guard count <= maximumSelectedSkills else {
      throw AgentError.budgetExceeded(
        "Selected skill count exceeds the managed prompt limit of \(maximumSelectedSkills)."
      )
    }
  }

  static func validateCatalogBytes(_ byteCount: Int) throws {
    guard byteCount <= maximumCatalogUTF8Bytes else {
      throw AgentError.budgetExceeded(
        "Selected skill catalog exceeds the managed prompt budget of \(maximumCatalogUTF8Bytes) UTF-8 bytes."
      )
    }
  }
}
