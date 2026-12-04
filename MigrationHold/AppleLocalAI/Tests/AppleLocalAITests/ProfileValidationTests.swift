import FoundationModels
import Testing
@testable import Aco

@Test func rejectsRequiredToolsWhenToolListIsEmpty() {
  #expect(throws: AcoError.requiredToolCallingWithoutTools) {
    _ = try AcoProfile(toolCallingMode: .required)
  }
}

@Test func rejectsNonPositiveHistoryLimit() {
  #expect(throws: AcoError.invalidHistoryLimit) {
    _ = try AcoProfile(historyPolicy: .recentEntries(0))
  }
}

@Test func rejectsNonPositiveMaximumResponseTokens() {
  for value in [0, -1] {
    #expect(throws: AcoError.invalidMaximumResponseTokens) {
      _ = try AcoProfile(maximumResponseTokens: value)
    }
  }
}

@Test func rejectsInvalidTemperature() {
  for value in [-0.01, 1.01, .nan, .infinity] {
    #expect(throws: AcoError.invalidTemperature) {
      _ = try AcoProfile(temperature: value)
    }
  }
}

@Test func mapsNativeModelCapabilitiesWithoutInventingCapabilities() {
  let capabilities = AcoModelCapabilities(
    LanguageModelCapabilities([.vision, .toolCalling])
  )

  #expect(capabilities.supportsVision)
  #expect(capabilities.supportsToolCalling)
  #expect(!capabilities.supportsGuidedGeneration)
  #expect(!capabilities.supportsReasoning)
}
