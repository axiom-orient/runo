/// Native generation policy, chosen by the host from the canonical Agent request.
/// Requiring a suggestion never approves or executes the suggested tool.
public enum FoundationModelsToolCallingMode: Sendable {
  case automatic
  case required
  case disabled
}
