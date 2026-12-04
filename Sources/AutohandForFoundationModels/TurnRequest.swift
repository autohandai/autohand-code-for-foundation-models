import Foundation
import FoundationModels
import ImageIO
import UniformTypeIdentifiers

/// One replayable request. Only encoded data and validation rules cross the async boundary.
struct TurnRequest {
  static let schemaTool = "autohand_structured_response"
  let body: Data
  let toolNames: Set<String>
  let guided: Bool
  let wrappedSchema: Bool
  let requiresTool: Bool

  init(_ request: LanguageModelExecutorGenerationRequest, model: AutohandModel) throws {
    let options = request.generationOptions
    let enabled = options.toolCallingMode == .disallowed ? [] : request.enabledToolDefinitions
    toolNames = Set(enabled.map(\.name))
    guard toolNames.count == enabled.count, !toolNames.contains(Self.schemaTool) else {
      throw AutohandGenerationError.invalidToolDefinitions
    }
    var tools = try enabled.map { definition in
      try Self.function(
        name: definition.name, description: definition.description,
        parameters: Self.schemaObject(definition.parameters))
    }
    // A required application tool must run before a dynamic profile permits the final answer.
    guided = request.schema != nil && options.toolCallingMode != .required
    requiresTool = guided || options.toolCallingMode == .required
    var payload: [String: Any] = [
      "model": model.rawValue, "stream": true,
      "messages": try request.transcript.compactMap(Self.message),
    ]
    if guided, let schema = request.schema {
      var object = try Self.schemaObject(schema)
      wrappedSchema = object["type"] as? String != "object"
      if wrappedSchema {
        // A function has object arguments even when a Generable's root is an array or scalar.
        let definitions = object.removeValue(forKey: "$defs")
        var envelope: [String: Any] = [
          "type": "object", "properties": ["value": object],
          "required": ["value"], "additionalProperties": false,
        ]
        envelope["$defs"] = definitions
        object = envelope
      }
      tools.append(
        Self.function(
          name: Self.schemaTool, description: "Return the final answer in this schema.",
          parameters: object))
      payload["tool_choice"] =
        tools.count == 1
        ? ["type": "function", "function": ["name": Self.schemaTool]] as Any
        : "required"
    } else {
      wrappedSchema = false
      if requiresTool {
        guard !tools.isEmpty else {
          throw AutohandGenerationError.unsupportedOption(
            "required tools without a tool definition")
        }
        payload["tool_choice"] = "required"
      }
    }
    if !tools.isEmpty { payload["tools"] = tools }
    payload["max_tokens"] = options.maximumResponseTokens
    payload["temperature"] = options.temperature
    if let sampling = options.samplingMode {
      switch sampling.kind {
      case .greedy: payload["temperature"] = 0
      case .randomTopK(let count, let seed):
        guard seed == nil else { throw AutohandGenerationError.unsupportedOption("sampling seeds") }
        payload["top_k"] = count
      case .randomProbabilityThreshold(let threshold, let seed):
        guard seed == nil else { throw AutohandGenerationError.unsupportedOption("sampling seeds") }
        payload["top_p"] = threshold
      @unknown default: throw AutohandGenerationError.unsupportedOption("this sampling mode")
      }
    }
    if let reasoning = request.contextOptions.reasoningLevel {
      guard model == .moa else {
        throw AutohandGenerationError.unsupportedOption("reasoning levels on Fantail")
      }
      switch reasoning {
      case .light: payload["reasoning_effort"] = "medium"
      case .moderate: payload["reasoning_effort"] = "high"
      case .deep: payload["reasoning_effort"] = "xhigh"
      case .custom(let effort) where ["medium", "high", "xhigh"].contains(effort):
        payload["reasoning_effort"] = effort
      default: throw AutohandGenerationError.unsupportedOption("this reasoning level")
      }
    }
    body = try JSONSerialization.data(withJSONObject: payload)
  }

  private static func function(name: String, description: String, parameters: [String: Any])
    -> [String: Any]
  {
    [
      "type": "function",
      "function": ["name": name, "description": description, "parameters": parameters],
    ]
  }

  private static func schemaObject(_ schema: GenerationSchema) throws -> [String: Any] {
    guard
      let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(schema))
        as? [String: Any]
    else {
      throw LanguageModelError.unsupportedGenerationGuide(
        .init(schemaName: schema.name, debugDescription: "Expected a JSON Schema object."))
    }
    return object
  }

  private static func message(_ entry: Transcript.Entry) throws -> [String: Any]? {
    switch entry {
    case .instructions(let value): return try contentMessage("system", value.segments, entry)
    case .prompt(let value): return try contentMessage("user", value.segments, entry)
    case .response(let value): return try contentMessage("assistant", value.segments, entry)
    case .toolCalls(let calls):
      return [
        "role": "assistant",
        "tool_calls": calls.map { call in
          [
            "id": call.id, "type": "function",
            "function": ["name": call.toolName, "arguments": call.arguments.jsonString],
          ]
        },
      ]
    case .toolOutput(let value):
      var message = try contentMessage("tool", value.segments, entry)
      message["tool_call_id"] = value.id
      return message
    case .reasoning:
      // Private reasoning from a previous turn is not part of the chat message history.
      return nil
    default: throw unsupported(entry)
    }
  }

  private static func contentMessage(
    _ role: String, _ segments: [Transcript.Segment],
    _ entry: Transcript.Entry
  ) throws -> [String: Any] {
    var texts: [String] = []
    var parts: [[String: Any]] = []
    var containsImage = false
    for segment in segments {
      let text: String
      switch segment {
      case .text(let segment): text = segment.content
      case .structure(let segment): text = segment.content.jsonString
      case .attachment(let segment):
        guard role == "user", case .image(let image) = segment.content else {
          throw unsupported(entry)
        }
        let bytes = NSMutableData()
        guard
          let destination = CGImageDestinationCreateWithData(
            bytes, UTType.png.identifier as CFString, 1, nil)
        else {
          throw unsupported(entry)
        }
        CGImageDestinationAddImage(
          destination, image.cgImage,
          [kCGImagePropertyOrientation: image.orientation.rawValue] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw unsupported(entry) }
        parts.append([
          "type": "image_url",
          "image_url": ["url": "data:image/png;base64," + (bytes as Data).base64EncodedString()],
        ])
        containsImage = true
        continue
      @unknown default: throw unsupported(entry)
      }
      texts.append(text)
      parts.append(["type": "text", "text": text])
    }
    return ["role": role, "content": containsImage ? parts as Any : texts.joined(separator: "\n")]
  }

  private static func unsupported(_ entry: Transcript.Entry) -> LanguageModelError {
    .unsupportedTranscriptContent(
      .init(
        unsupportedContent: [entry],
        debugDescription: "This transcript entry cannot be represented by an Autohand chat message."
      ))
  }
}
