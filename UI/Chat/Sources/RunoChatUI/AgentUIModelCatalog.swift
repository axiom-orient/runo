import Foundation
import Observation
import LanguageModelCore
import LanguageModelRuntime
import RunoManager

/// A display projection. Selection belongs to the session or the Agent definition.
/// Never contact remote model catalogs while refreshing the list of installed models.
@MainActor @Observable
final class AgentUIModelCatalog {
    private(set) var providers: [ModelProviderDescriptor] = []
    private(set) var states: [String: ModelProviderAvailability] = [:]
    private(set) var errors: [String: String] = [:]
    private(set) var localModels: [String: [ModelDescriptor]] = [:]
    private(set) var localError: String?
    @ObservationIgnored private var providerRead = 0
    @ObservationIgnored private var localRead = 0

    func invalidateReads() {
        providerRead += 1
        localRead += 1
    }

    func invalidate(providerID: String) {
        invalidateReads()
        states.removeValue(forKey: providerID)
        localModels.removeValue(forKey: providerID)
    }

    func readProviders(using manager: AgentManager) async {
        providerRead += 1
        let reading = providerRead
        let descriptors = await manager.providerCatalog()
        var next: [String: ModelProviderAvailability] = [:]
        var failures: [String: String] = [:]
        for provider in descriptors {
            guard reading == providerRead, !Task.isCancelled else { return }
            do { next[provider.id] = try await manager.providerAvailability(providerID: provider.id) }
            catch { failures[provider.id] = error.localizedDescription }
        }
        guard reading == providerRead, !Task.isCancelled else { return }
        if providers.filter({ $0.kind == .onDevice }) != descriptors.filter({ $0.kind == .onDevice }) {
            localRead += 1
            localModels = [:]
            localError = nil
        }
        providers = descriptors
        states = next
        errors = failures
    }

    func readLocalModels(using manager: AgentManager) async {
        localRead += 1
        let reading = localRead
        var next: [String: [ModelDescriptor]] = [:]
        var failures: [String] = []
        for provider in providers where provider.kind == .onDevice {
            guard reading == localRead, !Task.isCancelled else { return }
            do { next[provider.id] = try await manager.modelCatalog(providerID: provider.id) }
            catch { failures.append(provider.displayName + " — " + error.localizedDescription) }
        }
        guard reading == localRead, !Task.isCancelled else { return }
        localModels = next
        localError = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    func availability(for selection: ModelProviderSelection, presets: [AgentUILocalModel]) -> ModelProviderAvailability? {
        let state = states[selection.providerID]
        guard state == .available, let id = selection.modelID,
              presets.contains(where: { $0.providerID == selection.providerID }) else { return state }
        guard let models = localModels[selection.providerID] else { return nil }
        return models.contains { $0.id == id } ? .available : .unavailable("model.missing_selection")
    }

    func installedModel(for preset: AgentUILocalModel, selected: ModelProviderSelection?) -> ModelDescriptor? {
        guard let models = localModels[preset.providerID] else { return nil }
        if let id = preset.pinnedModelID { return models.first { $0.id == id } }
        guard !preset.requiresPinnedIdentity else { return nil }
        let matches = models.filter { $0.displayName == preset.repositoryID }
        if let selected, selected.providerID == preset.providerID,
           let active = matches.first(where: { $0.id == selected.modelID }) { return active }
        return matches.count == 1 ? matches.first : nil
    }
}
