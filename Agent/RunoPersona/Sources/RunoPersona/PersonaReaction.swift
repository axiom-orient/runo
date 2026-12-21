/// The speaker's role with this partner, independent of the speaker's appearance.
public enum PersonaRelationship: Sendable, Equatable {
  case companion
  case professional
  case peer
}

/// A response direction for the host's wording and performance. It says
/// nothing about the user's feelings and grants no authority to act.
public enum PersonaReaction: Sendable, Equatable {
  case listen
  case exploreTogether
  case offerHelp
  case takeTurns
  case reminisce
  case welcomeBack
  case celebrate
  case thank
  case reassure

  public enum Moment: Sendable, Equatable {
    case opening
    case explanation
    case waiting
    /// A separate, verified memory is currently being presented by the host.
    case recalling
    /// The host has accepted a response to the memory it actually presented.
    case acknowledged
    /// The host requests a gentler pace. No proposal is accepted or executed.
    case pause
  }
}

extension Persona.Turn {
  /// Re-evaluating a visible turn never changes the move or its evidence.
  public func reaction(to moment: PersonaReaction.Moment = .opening) -> PersonaReaction {
    guard move != .listen else { return .listen }
    switch moment {
    case .waiting:
      return .listen
    case .pause:
      return relationship == .peer ? .listen : .reassure
    case .acknowledged:
      return relationship == .professional ? .thank : .celebrate
    case .recalling:
      return recognition
    case .opening:
      if memory != nil { return recognition }
    case .explanation:
      guard case .invite = move else { return .listen }
      if relationship == .professional { return .reassure }
      if relationship == .companion, initiative == .explore { return .celebrate }
    }

    switch initiative {
    case .explore: return .exploreTogether
    case .routine: return .offerHelp
    case .familiar: return .takeTurns
    }
  }

  private var recognition: PersonaReaction {
    switch relationship {
    case .companion: .reminisce
    case .professional: .welcomeBack
    case .peer: .celebrate
    }
  }
}
