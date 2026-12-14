import Foundation

/// A host-confirmed episode. Witnesses and intentions do not count as participants.
/// The host owns the journal and interprets its own actor, topic and world identifiers.
public struct SharedEpisode<World: Equatable & Sendable, Actor: Hashable & Sendable, Topic: Hashable & Sendable>: Sendable, Equatable {
  public let world: World
  public let revision: Int
  public let at: Date
  public let participants: Set<Actor>
  public let topic: Topic

  public init(world: World, revision: Int, at: Date, participants: Set<Actor>, topic: Topic) {
    self.world = world
    self.revision = revision
    self.at = at
    self.participants = participants
    self.topic = topic
  }
}

/// Evidence of familiarity within the supplied journal window. The time span
/// is not time spent together, and repeated contact does not imply trust.
public struct SharedHistory<Topic: Hashable & Sendable>: Equatable, Sendable {
  public let episodeCount: Int
  /// Only topics both participants share and the host allows in this turn.
  public let topics: Set<Topic>
  public let firstAt: Date
  public let lastAt: Date
}

/// Stable preferences. A decision is a proposal, never a performed action.
public struct Persona<Actor: Hashable & Sendable, Topic: Hashable & Sendable>: Sendable {
  public enum Initiative: Sendable, Equatable {
    /// Keep returning to a familiar activity.
    case familiar
    /// Offer the least recently shared activity, preferring new experiences.
    case explore
    /// Follow the character's standing priority regardless of history.
    case routine
  }

  public enum Move: Equatable, Sendable {
    case invite(Topic)
    case acknowledge(Topic)
    case listen
  }

  public enum Recall: Sendable, Equatable {
    /// If the proposal is new, another shared topic can provide context.
    case anySharedTopic
    /// A new topic should not prompt an unrelated anecdote.
    case sameTopic
  }

  public struct Turn<World: Equatable & Sendable>: Equatable, Sendable {
    public let move: Move
    public let memory: SharedEpisode<World, Actor, Topic>?
    /// Nil when there is no usable evidence. Never infer a first meeting from nil.
    public let history: SharedHistory<Topic>?
    public let relationship: PersonaRelationship
    let initiative: Initiative
  }

  public let actor: Actor
  public let interests: [Topic]
  public let initiative: Initiative

  public init(actor: Actor, interests: [Topic], initiative: Initiative) {
    self.actor = actor
    self.interests = interests
    self.initiative = initiative
  }

  /// The host supplies the available topics and any actual encounter.
  /// A relationship alone never establishes that the two actors have met.
  public func turn<World>(
    with partner: Actor, relationship: PersonaRelationship = .peer, in world: World,
    through revision: Int, at now: Date, available: Set<Topic>, reunionAt: Topic? = nil,
    episodes: [SharedEpisode<World, Actor, Topic>]
  ) -> Turn<World> {
    turn(with: partner, relationship: relationship, in: world, through: revision, at: now,
         available: available, reunionAt: reunionAt, episodes: episodes, recall: .anySharedTopic)
  }

  /// Recall limits which episode can be mentioned, not which evidence informs the decision.
  public func turn<World>(
    with partner: Actor, relationship: PersonaRelationship = .peer, in world: World,
    through revision: Int, at now: Date, available: Set<Topic>, reunionAt: Topic? = nil,
    episodes: [SharedEpisode<World, Actor, Topic>], recall: Recall
  ) -> Turn<World> {
    typealias Episode = SharedEpisode<World, Actor, Topic>
    var history: SharedHistory<Topic>?
    func result(_ move: Move, _ memory: Episode? = nil) -> Turn<World> {
      Turn(move: move, memory: memory, history: history, relationship: relationship, initiative: initiative)
    }
    guard partner != actor, revision >= 0, now.timeIntervalSinceReferenceDate.isFinite else {
      return result(.listen)
    }
    func earlier(_ a: Episode, _ b: Episode) -> Bool { (a.at, a.revision) < (b.at, b.revision) }
    var latest: [Topic: Episode] = [:]
    var seen: [Int: Episode] = [:]
    var count = 0
    var firstAt = now
    for event in episodes where event.world == world && event.revision > 0
      && event.revision <= revision && event.at <= now && event.at.timeIntervalSinceReferenceDate.isFinite {
      if let prior = seen[event.revision] {
        guard prior == event else { return result(.listen) }
        continue
      }
      seen[event.revision] = event
      guard available.contains(event.topic), event.participants.contains(actor),
            event.participants.contains(partner) else { continue }
      count += 1
      firstAt = min(firstAt, event.at)
      if let previous = latest[event.topic], !earlier(previous, event) { continue }
      latest[event.topic] = event
    }
    let last = latest.values.max(by: earlier)
    if let last {
      history = SharedHistory(episodeCount: count, topics: Set(latest.keys),
                              firstAt: firstAt, lastAt: last.at)
    }
    if let reunionAt, let event = latest[reunionAt] {
      return result(.acknowledge(reunionAt), event)
    }
    let choices = interests.lazy.filter(available.contains)
    guard var choice = choices.first else { return result(.listen) }
    for candidate in choices.dropFirst() {
      let current = latest[choice]
      let alternative = latest[candidate]
      switch initiative {
      case .routine: break
      case .familiar:
        if let alternative, current.map({ earlier($0, alternative) }) ?? true { choice = candidate }
      case .explore:
        if let current, alternative.map({ earlier($0, current) }) ?? true { choice = candidate }
      }
    }
    let memory = latest[choice] ?? (recall == .anySharedTopic ? last : nil)
    return result(.invite(choice), memory)
  }
}
