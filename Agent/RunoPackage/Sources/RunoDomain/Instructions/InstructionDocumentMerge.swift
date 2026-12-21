package enum InstructionDocumentMergeMode: String, Sendable {
    case append
    case replaceParent = "replace-parent"
    case replaceProjectChain = "replace-project-chain"
}

package enum InstructionDocumentFrontMatter {
    package static let delimiter = "---"
    package static let mergeModeKey = "runo-merge"
}
