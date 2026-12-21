import Foundation
import LanguageModelCore

/// A host-authored observation for one conversation turn. Never a memory writer
/// or a grant to execute an action. Keep private material out of remote requests.
public struct AgentCharacterScene: Equatable, Sendable {
  public enum Perspective: String, Sendable {
    /// Only shared confirms that both the speaker and the current partner took part.
    case shared, participated, witnessed, reported
  }

  public struct Recall: Equatable, Sendable {
    public let sourceID: String
    public let perspective: Perspective
    public let fact: String

    public init(sourceID: String, perspective: Perspective, fact: String) {
      self.sourceID = sourceID
      self.perspective = perspective
      self.fact = fact
    }
  }

  public let agentID: String
  public let sessionID: String
  public let role: String
  public let goal: String
  public let relationship: String
  public let mood: String
  public let recall: Recall?

  public init(agentID: String, sessionID: String, role: String, goal: String,
              relationship: String = "", mood: String = "", recall: Recall? = nil) throws {
    var required = [agentID, sessionID, role, goal]
    if let recall { required += [recall.sourceID, recall.fact] }
    guard required.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
          (required + [relationship, mood]).allSatisfy({ $0.utf8.count <= 512 && !$0.contains("\0") })
    else { throw AgentResponseError.invalidRequest }
    self.agentID = agentID
    self.sessionID = sessionID
    self.role = role
    self.goal = goal
    self.relationship = relationship
    self.mood = mood
    self.recall = recall
  }

  // Scope and source identifiers stay out of the generated system instructions.
  func data(includeBinding: Bool) -> JSONValue {
    var fields: [String: JSONValue] = ["role": .string(role), "goal": .string(goal),
      "relationship": .string(relationship), "mood": .string(mood)]
    if includeBinding {
      fields["agentID"] = .string(agentID)
      fields["sessionID"] = .string(sessionID)
    }
    if let recall {
      fields["perspective"] = .string(recall.perspective.rawValue)
      fields["fact"] = .string(recall.fact)
      if includeBinding { fields["sourceID"] = .string(recall.sourceID) }
    }
    return .object(fields)
  }

  init(data: JSONValue) throws {
    func value(_ key: String) throws -> String {
      guard let text = data[key]?.stringValue else { throw AgentResponseError.invalidRequest }
      return text
    }
    var recall: Recall?
    if data["perspective"] != nil {
      guard let view = Perspective(rawValue: try value("perspective")) else { throw AgentResponseError.invalidRequest }
      recall = try Recall(sourceID: value("sourceID"), perspective: view, fact: value("fact"))
    }
    try self.init(agentID: value("agentID"), sessionID: value("sessionID"), role: value("role"),
                  goal: value("goal"), relationship: value("relationship"), mood: value("mood"), recall: recall)
    guard self.data(includeBinding: true) == data else { throw AgentResponseError.invalidRequest }
  }
}
