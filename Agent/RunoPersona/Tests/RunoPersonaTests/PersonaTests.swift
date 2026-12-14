import Foundation
import RunoPersona
import Testing

private typealias Episode = SharedEpisode<String, String, String>
private let now = Date(timeIntervalSince1970: 50)
private func episode(_ topic: String, _ revision: Int, actors: Set<String> = ["guest", "host"],
                     world: String = "one", delay: Double = 0) -> Episode {
  Episode(world: world, revision: revision, at: now.addingTimeInterval(delay), participants: actors, topic: topic)
}
private func turn(_ style: Persona<String, String>.Initiative, _ history: [Episode],
                  at location: String? = nil, available: Set<String> = ["books", "music"],
                  relationship: PersonaRelationship = .peer) -> Persona<String, String>.Turn<String> {
  Persona(actor: "host", interests: ["books", "music"], initiative: style)
    .turn(with: "guest", relationship: relationship, in: "one", through: 9, at: now,
          available: available, reunionAt: location, episodes: history)
}

@Test func sameSceneDifferentMotives() {
  let first = episode("books", 1)
  #expect(turn(.explore, [first]).move == .invite("music"))
  #expect(turn(.familiar, [first]).move == .invite("books"))
  #expect(turn(.routine, [episode("music", 1)]).move == .invite("books"))
  #expect(turn(.routine, [], available: []).move == .listen)
  #expect(turn(.explore, [first], available: ["books"]).move == .invite("books"))
}

@Test func relationshipScopeAndTimePrecedeRecall() {
  let visit = turn(.familiar, [
    episode("books", 1, actors: ["host"]), episode("books", 2, actors: ["guest"]),
    episode("books", 3, world: "two"), episode("books", 4, delay: 1), episode("books", 10),
  ], at: "books")
  #expect(visit.memory == nil)
  #expect(visit.move == .invite("books"))
  #expect(visit.reaction() == .takeTurns)
}

@Test func initiativeAndRelationshipAreIndependentOfSharedHistory() {
  let first = turn(.explore, [], relationship: .companion)
  #expect(first.reaction() == .exploreTogether)
  #expect(first.reaction(to: .explanation) == .celebrate)
  #expect(turn(.routine, [], relationship: .companion).reaction() == .offerHelp)
  #expect(turn(.familiar, [], relationship: .companion).reaction() == .takeTurns)
  let visit = episode("books", 1)
  for (role, expected) in [(PersonaRelationship.companion, PersonaReaction.reminisce),
                           (.professional, .welcomeBack), (.peer, .celebrate)] {
    let next = turn(.explore, [visit], relationship: role)
    #expect(next.reaction() == expected)
    #expect(next.reaction(to: .waiting) == .listen)
    #expect(next.memory == visit)
    #expect(next.move == .invite("music"))
    let here = turn(.explore, [visit], at: "books", relationship: role)
    #expect(here.reaction() == expected)
    #expect(here.reaction(to: .explanation) == .listen)
  }
}

@Test func presentationCanChangeWithoutCreatingAVisitOrAcceptingAnOffer() {
  let proposal = turn(.routine, [], relationship: .professional)
  #expect(proposal.reaction() == .offerHelp)
  #expect(proposal.reaction(to: .explanation) == .reassure)
  #expect(proposal.reaction(to: .pause) == .reassure)
  #expect(proposal.reaction(to: .recalling) == .welcomeBack)
  #expect(proposal.reaction(to: .acknowledged) == .thank)
  #expect(proposal.memory == nil)
  #expect(proposal.move == .invite("books"))
  #expect(proposal.reaction() == .offerHelp)

  let invalid = turn(.explore, [episode("books", 1), episode("music", 1)], relationship: .companion)
  for moment in [PersonaReaction.Moment.opening, .recalling, .explanation, .pause, .acknowledged, .waiting] {
    #expect(invalid.reaction(to: moment) == .listen)
  }
}

@Test func locationPrecedesRecencyAndReplayIsStable() {
  let first = episode("books", 1)
  let second = episode("music", 2)
  let visit = turn(.familiar, [second, first, second], at: "books")
  #expect(visit.move == .acknowledge("books"))
  #expect(visit.memory == first)
  #expect(turn(.familiar, [first, second]).move == .invite("music"))
  #expect(turn(.explore, [first, second]).move == .invite("books"))
  #expect(turn(.routine, [first, episode("music", 1)]).move == .listen)
}

@Test func anUnavailableTopicCannotSurfaceAsAnUnrelatedMemory() {
  let hidden = episode("private", 1)
  let next = turn(.familiar, [hidden], at: "private")
  #expect(next.memory == nil)
  #expect(next.move == .invite("books"))
  let known = episode("music", 2)
  #expect(turn(.explore, [known, hidden]).memory == known)
}

@Test func sharedHistoryUsesOnlyDistinctAdmittedEpisodes() throws {
  let first = episode("books", 3, delay: -86_400)
  let latest = episode("books", 2)
  let other = episode("music", 1)
  let entries = [latest, first, other, first, latest,
                 episode("private", 4, delay: -900_000), episode("music", 5, actors: ["guest"]),
                 episode("music", 6, world: "two"), episode("music", 7, delay: 1),
                 episode("music", 8, delay: .nan), episode("music", 10)]
  let visit = turn(.familiar, entries, relationship: .professional)
  #expect(visit == turn(.familiar, entries.reversed(), relationship: .professional))
  let history = try #require(visit.history)
  #expect(history.episodeCount == 3)
  #expect(history.topics == ["books", "music"])
  #expect(history.firstAt == first.at)
  #expect(history.lastAt == latest.at)
  #expect(visit.memory == latest)
  #expect(visit.reaction() == .welcomeBack)
  let limited = turn(.routine, entries, available: ["music"])
  #expect(limited.history?.episodeCount == 1)
  #expect(limited.history?.topics == ["music"])
  #expect(turn(.explore, entries, available: []).history == nil)
}

@Test func correctionsAndConflictsCannotLeaveStaleFamiliarity() {
  let one = episode("books", 1)
  let two = episode("music", 2)
  let repeated = turn(.routine, [one, two])
  let single = turn(.routine, [one])
  #expect(repeated.memory == single.memory)
  #expect(repeated.history?.episodeCount == 2)
  #expect(single.history?.episodeCount == 1)
  #expect(turn(.routine, []).history == nil)
  let conflict = turn(.routine, [one, two, episode("music", 1)], at: "books")
  #expect(conflict.move == .listen)
  #expect(conflict.memory == nil)
  #expect(conflict.history == nil)
}

@Test func aFamiliarPartnerCanStartANewTopicWithoutAnAnecdote() {
  let book = episode("books", 1)
  let guide = Persona(actor: "host", interests: ["books", "music"], initiative: .explore)
  let next = guide.turn(with: "guest", relationship: .companion, in: "one", through: 1, at: now,
                        available: ["books", "music"], episodes: [book], recall: .sameTopic)
  let original = turn(.explore, [book], relationship: .companion)
  #expect(original.memory == book)
  #expect(next.history == original.history)
  #expect(next.move == .invite("music"))
  #expect(next.memory == nil)
  #expect(next.reaction() == .exploreTogether)
  let related = guide.turn(with: "guest", in: "one", through: 1, at: now,
                           available: ["books"], episodes: [book], recall: .sameTopic)
  #expect(related.move == .invite("books"))
  #expect(related.memory == book)
  let here = guide.turn(with: "guest", in: "one", through: 1, at: now,
                        available: ["books", "music"], reunionAt: "books", episodes: [book], recall: .sameTopic)
  #expect(here.move == .acknowledge("books"))
  #expect(here.memory == book)
}

@Test func listeningDoesNotRequireAnInvitationOrDisclosure() {
  let listener = Persona<String, String>(actor: "host", interests: [], initiative: .routine)
  let book = episode("books", 1)
  func listen(to partner: String) -> Persona<String, String>.Turn<String> {
    listener.turn(with: partner, in: "one", through: 1, at: now,
                  available: ["books"], episodes: [book])
  }
  let visit = listen(to: "guest")
  #expect(visit.move == .listen)
  #expect(visit.history?.episodeCount == 1)
  #expect(visit.memory == nil)
  #expect(visit.reaction() == .listen)
  #expect(listen(to: "host").history == nil)
  #expect(listen(to: "stranger").history == nil)
}

@Test func reunionDoesNotReplaceMoreRecentEvidence() throws {
  let earlier = episode("books", 1, delay: -100)
  let recent = episode("music", 2)
  let visit = turn(.familiar, [recent, earlier], at: "books")
  let history = try #require(visit.history)
  #expect(visit.memory == earlier)
  #expect(history.lastAt == recent.at)
  #expect(history.topics == ["books", "music"])
  #expect(history == turn(.routine, [earlier, recent]).history)
}
