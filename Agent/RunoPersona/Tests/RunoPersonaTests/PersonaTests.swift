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
                  at location: String? = nil, available: Set<String> = ["books", "music"]) -> Persona<String, String>.Turn<String> {
  Persona(actor: "host", interests: ["books", "music"], initiative: style)
    .turn(with: "guest", in: "one", through: 9, at: now, available: available, reunionAt: location, episodes: history)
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
