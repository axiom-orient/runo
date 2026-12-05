#if canImport(FoundationModels, _version: 2)
  import Foundation
  import FoundationModels
  import LanguageModelCore

  @available(iOS 27.0, macOS 27.0, visionOS 27.0, *)
  struct FoundationToolSchema: Tool {
    typealias Arguments = GeneratedContent
    let name: String
    let description: String
    let parameters: GenerationSchema

    init(_ tool: ModelTool, index: Int) throws {
      name = tool.name
      description = tool.description
      guard tool.inputSchema["type"]?.stringValue == "object" else {
        throw ModelGenerationFailure(
          .invalidRequest, "Apple tool arguments require an object schema.")
      }
      parameters = try GenerationSchema(
        root: Self.schema(tool.inputSchema, name: "tool_\(index)", depth: 0), dependencies: [])
    }

    func call(arguments: GeneratedContent) async throws -> String {
      // onToolCall must stop dispatch. The provider never owns execution authority.
      throw ModelGenerationFailure(
        .policyViolation, "Agent-owned tools cannot execute in the model provider.")
    }

    private static func schema(_ value: JSONValue, name: String, depth: Int) throws
      -> DynamicGenerationSchema
    {
      guard depth <= 16, let object = value.objectValue,
        let type = object["type"]?.stringValue
      else { throw unsupported("missing type or excessive schema depth") }
      for key in ["description", "title", "$schema", "$comment"] {
        guard object[key] == nil || object[key]?.stringValue != nil else {
          throw unsupported("schema metadata must be text")
        }
      }
      let metadata: Set<String> = ["type", "description", "title", "$schema", "$comment"]
      func allow(_ keys: Set<String>) throws {
        guard Set(object.keys).isSubset(of: metadata.union(keys)) else {
          throw unsupported("unsupported constraints in \(name)")
        }
      }
      switch type {
      case "object":
        try allow(["properties", "required", "additionalProperties"])
        guard object["additionalProperties"] == .bool(false),
          let properties = object["properties"]?.objectValue,
          let requiredValues = object["required"]?.arrayValue,
          requiredValues.allSatisfy({ $0.stringValue != nil })
        else {
          throw unsupported(
            "objects must declare properties, required, and additionalProperties: false")
        }
        let required = requiredValues.compactMap(\.stringValue)
        guard Set(required).count == required.count,
          Set(required).isSubset(of: Set(properties.keys))
        else {
          throw unsupported("invalid required properties")
        }
        let fields = try properties.sorted { $0.key < $1.key }.enumerated().map { index, property in
          DynamicGenerationSchema.Property(
            name: property.key, description: propertyDescription(property.value),
            schema: try schema(property.value, name: "\(name)_\(index)", depth: depth + 1),
            isOptional: !required.contains(property.key))
        }
        return DynamicGenerationSchema(
          name: name, description: object["description"]?.stringValue, properties: fields)
      case "string":
        try allow(["enum", "minLength", "maxLength"])
        let minimum = try nonnegative(object["minLength"])
        let maximum = try nonnegative(object["maxLength"])
        if let maximum, (minimum ?? 0) > maximum { throw unsupported("invalid string bounds") }
        if let values = object["enum"] {
          guard let array = values.arrayValue, !array.isEmpty,
            array.allSatisfy({ $0.stringValue != nil })
          else { throw unsupported("invalid string enum") }
          let choices = array.compactMap(\.stringValue).filter {
            $0.unicodeScalars.count >= (minimum ?? 0)
              && $0.unicodeScalars.count <= (maximum ?? Int.max)
          }
          guard !choices.isEmpty else { throw unsupported("empty constrained string enum") }
          return DynamicGenerationSchema(name: name, anyOf: choices)
        }
        // String length remains in the canonical Agent schema. The system
        // model rejects dot-all regexes and can stall on large bounded patterns;
        // expose length constraints as guidance, never claim native enforcement.
        return DynamicGenerationSchema(type: String.self)
      case "integer":
        try allow(["minimum", "maximum"])
        var guides: [GenerationGuide<Int>] = []
        let minimum = try integer(object["minimum"])
        let maximum = try integer(object["maximum"])
        if let minimum, let maximum, minimum > maximum {
          throw unsupported("invalid integer bounds")
        }
        if let minimum { guides.append(.minimum(minimum)) }
        if let maximum { guides.append(.maximum(maximum)) }
        return DynamicGenerationSchema(type: Int.self, guides: guides)
      case "number":
        try allow(["minimum", "maximum"])
        var guides: [GenerationGuide<Double>] = []
        let minimum = try number(object["minimum"])
        let maximum = try number(object["maximum"])
        if let minimum, let maximum, minimum > maximum {
          throw unsupported("invalid numeric bounds")
        }
        if let minimum { guides.append(.minimum(minimum)) }
        if let maximum { guides.append(.maximum(maximum)) }
        return DynamicGenerationSchema(type: Double.self, guides: guides)
      case "boolean":
        try allow([])
        return DynamicGenerationSchema(type: Bool.self)
      case "array":
        try allow(["items", "minItems", "maxItems"])
        guard let items = object["items"] else { throw unsupported("array items missing") }
        let minimum = try nonnegative(object["minItems"])
        let maximum = try nonnegative(object["maxItems"])
        if let minimum, let maximum, minimum > maximum { throw unsupported("invalid array bounds") }
        return DynamicGenerationSchema(
          arrayOf: try schema(items, name: name + "_item", depth: depth + 1),
          minimumElements: minimum, maximumElements: maximum)
      default: throw unsupported("unsupported type \(type)")
      }
    }

    private static func propertyDescription(_ schema: JSONValue) -> String? {
      var parts = schema["description"]?.stringValue.map { [$0] } ?? []
      for key in ["minLength", "maxLength"] {
        if let value = schema[key] {
          parts.append("JSON Schema \(key): \(value.numberValue.map { String($0) } ?? "invalid")")
        }
      }
      return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func integer(_ value: JSONValue?) throws -> Int? {
      guard let value else { return nil }
      switch value {
      case .integer(let raw):
        guard let result = Int(exactly: raw) else {
          throw unsupported("integer bound out of range")
        }
        return result
      case .number(let raw):
        guard let result = Int(exactly: raw) else { throw unsupported("integer bound required") }
        return result
      default: throw unsupported("integer bound required")
      }
    }
    private static func nonnegative(_ value: JSONValue?) throws -> Int? {
      let result = try integer(value)
      if let result, result < 0 { throw unsupported("nonnegative bound required") }
      return result
    }
    private static func number(_ value: JSONValue?) throws -> Double? {
      guard let value else { return nil }
      guard let result = value.numberValue, result.isFinite else {
        throw unsupported("finite numeric bound required")
      }
      return result
    }
    private static func unsupported(_ detail: String) -> ModelGenerationFailure {
      ModelGenerationFailure(.invalidRequest, "Unsupported Apple tool schema: \(detail).")
    }
  }
#endif
