import Foundation
import FoundationModels

private struct CompletionChunk: Decodable {
  struct Choice: Decodable {
    struct Delta: Decodable {
      struct Tool: Decodable {
        struct Function: Decodable {
          var name: String?
          var arguments: String?
        }
        var index: Int
        var id: String?
        var type: String?
        var function: Function?
      }
      var content: String?
      var refusal: String?
      var tool_calls: [Tool]?
    }
    var index: Int
    var delta: Delta
    var finish_reason: String?
  }
  struct UpstreamError: Decodable {}
  struct Usage: Decodable {
    struct InputDetails: Decodable { let cached_tokens: Int? }
    struct OutputDetails: Decodable { let reasoning_tokens: Int? }
    let prompt_tokens: Int?
    let completion_tokens: Int?
    let input_tokens: Int?
    let output_tokens: Int?
    let total_tokens: Int?
    let prompt_tokens_details: InputDetails?
    let input_tokens_details: InputDetails?
    let completion_tokens_details: OutputDetails?
    let cache_read_input_tokens: Int?
    let cached_tokens: Int?

    // Some providers report visible and reasoning output separately. Include reasoning
    // in the output total only when the provider's own total confirms that convention.
    func counts() throws -> LanguageModelExecutorGenerationChannel.Usage {
      guard let input = prompt_tokens ?? input_tokens,
        let visible = completion_tokens ?? output_tokens,
        input >= 0, visible >= 0, visible <= Int.max - input
      else { throw AutohandGenerationError.invalidResponse }
      let cached =
        prompt_tokens_details?.cached_tokens ?? input_tokens_details?.cached_tokens
        ?? cache_read_input_tokens ?? cached_tokens ?? 0
      let reasoning = completion_tokens_details?.reasoning_tokens ?? 0
      guard reasoning >= 0, (0...input).contains(cached) else {
        throw AutohandGenerationError.invalidResponse
      }
      let base = input + visible
      let separate = reasoning <= Int.max - base && total_tokens == base + reasoning
      let output = separate ? visible + reasoning : visible
      guard reasoning <= output else { throw AutohandGenerationError.invalidResponse }
      return .init(
        input: .init(totalTokenCount: input, cachedTokenCount: cached),
        output: .init(totalTokenCount: output, reasoningTokenCount: reasoning))
    }
  }
  var id: String?
  var model: String?
  var choices: [Choice]?
  var error: UpstreamError?
  var usage: Usage?
}

/// Holds incomplete calls until the SDK has consumed [DONE]. Apple receives the
/// complete batch only after every call passes validation.
struct TurnOutput {
  private struct Call {
    var id: String?
    var name = ""
    var arguments = ""
  }
  let turn: TurnRequest
  private var calls: [Int: Call] = [:]
  private var completionID: String?
  private var pendingCallBytes = 0
  private var refusal = ""
  private var finish: String?
  private var hasText = false
  private var usage: CompletionChunk.Usage?
  private let decoder = JSONDecoder()

  init(turn: TurnRequest) { self.turn = turn }

  mutating func receive(_ data: Data) throws -> String? {
    let chunk: CompletionChunk
    do { chunk = try decoder.decode(CompletionChunk.self, from: data) } catch {
      throw AutohandGenerationError.invalidResponse
    }
    guard chunk.error == nil else { throw AutohandGenerationError.upstreamFailure }
    if let model = chunk.model, model != turn.model.rawValue {
      throw AutohandGenerationError.modelMismatch
    }
    // An ID is optional on compatible endpoints. Store only bounded, printable identifiers.
    if completionID == nil, let id = chunk.id, (1...256).contains(id.utf8.count),
      id.utf8.allSatisfy({ (33...126).contains($0) })
    {
      completionID = id
    }
    if let counts = chunk.usage { usage = counts }
    if chunk.choices?.isEmpty == true, chunk.usage != nil { return nil }
    guard let choices = chunk.choices, choices.count == 1, let choice = choices.first,
      choice.index == 0
    else { throw AutohandGenerationError.invalidResponse }
    if let finish {
      // Fantail sends provisional and final usage with the terminal choice repeated.
      // Only a receipt for the already-finished choice may follow its stop marker.
      guard chunk.usage != nil, choice.finish_reason == finish,
        (choice.delta.content ?? "").isEmpty, (choice.delta.refusal ?? "").isEmpty,
        (choice.delta.tool_calls ?? []).isEmpty
      else { throw AutohandGenerationError.invalidResponse }
      return nil
    }
    if let explanation = choice.delta.refusal {
      // Preserve the user-visible explanation, including fragmented tokens, without allowing
      // an open stream to retain unlimited output on the device.
      guard explanation.utf8.count <= 64 * 1024 - refusal.utf8.count else {
        throw AutohandGenerationError.invalidResponse
      }
      refusal += explanation
    }
    for fragment in choice.delta.tool_calls ?? [] {
      guard fragment.index >= 0, fragment.type == nil || fragment.type == "function" else {
        throw AutohandGenerationError.invalidResponse
      }
      let idBytes = calls[fragment.index]?.id == nil ? fragment.id?.utf8.count ?? 0 : 0
      let addedBytes =
        idBytes + (fragment.function?.name?.utf8.count ?? 0)
        + (fragment.function?.arguments?.utf8.count ?? 0)
      guard fragment.index < 128, addedBytes <= 4 * 1024 * 1024 - pendingCallBytes else {
        throw AutohandGenerationError.toolCallLimit
      }
      pendingCallBytes += addedBytes
      // Mutate in place to keep repeated fragments amortized linear in their byte count.
      if let id = fragment.id {
        if let existing = calls[fragment.index]?.id, existing != id {
          throw AutohandGenerationError.invalidResponse
        }
        calls[fragment.index, default: Call()].id = id
      }
      if let name = fragment.function?.name { calls[fragment.index, default: Call()].name += name }
      if let args = fragment.function?.arguments {
        calls[fragment.index, default: Call()].arguments += args
      }
    }
    finish = choice.finish_reason
    if let text = choice.delta.content, !text.isEmpty {
      hasText = true
      if !turn.guided && refusal.isEmpty { return text }
    }
    return nil
  }

  func complete() throws -> [LanguageModelExecutorGenerationChannel.Event] {
    typealias Event = LanguageModelExecutorGenerationChannel.Event
    var events: [Event] = []
    if !refusal.isEmpty {
      guard finish != nil else { throw AutohandGenerationError.invalidResponse }
      throw LanguageModelError.refusal(
        .init(explanation: refusal, debugDescription: "The model declined this request."))
    }
    switch finish {
    case "stop" where calls.isEmpty && !turn.requiresTool && hasText:
      break
    case "tool_calls":
      guard !calls.isEmpty else { throw AutohandGenerationError.invalidResponse }
      var ids = Set<String>()
      for index in 0..<calls.count {
        guard let call = calls[index], let id = call.id, !id.isEmpty, ids.insert(id).inserted,
          let object = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))
            as? [String: Any]
        else { throw AutohandGenerationError.invalidResponse }
        if call.name == TurnRequest.schemaTool {
          guard turn.guided, calls.count == 1 else { throw AutohandGenerationError.invalidResponse }
          let json: String
          if turn.wrappedSchema {
            guard let value = object["value"] else { throw AutohandGenerationError.invalidResponse }
            let bytes = try JSONSerialization.data(
              withJSONObject: value, options: [.fragmentsAllowed])
            json = String(decoding: bytes, as: UTF8.self)
          } else {
            json = call.arguments
          }
          events.append(.response(action: .appendText(json, tokenCount: 0)))
        } else {
          guard turn.toolNames.contains(call.name) else {
            throw AutohandGenerationError.invalidResponse
          }
          events.append(
            .toolCalls(
              action: .toolCall(
                id: id, name: call.name,
                action: .appendArguments(call.arguments, tokenCount: 0))))
          if let completionID {
            events.append(
              .toolCalls(
                action: .toolCall(
                  id: id, name: call.name,
                  action: .updateMetadata(["autohand.completionID": completionID]))))
          }
        }
      }
    case "length": throw AutohandGenerationError.outputLimit
    case "content_filter":
      throw LanguageModelError.guardrailViolation(
        .init(debugDescription: "The upstream service filtered this response."))
    default: throw AutohandGenerationError.invalidResponse
    }
    let endsWithTool = calls.values.contains { $0.name != TurnRequest.schemaTool }
    if !endsWithTool, let completionID {
      events.append(.response(action: .updateMetadata(["autohand.completionID": completionID])))
    }
    if let usage {
      let counts = try usage.counts()
      events.append(
        endsWithTool
          ? .toolCalls(action: .updateUsage(input: counts.input, output: counts.output))
          : .response(action: .updateUsage(input: counts.input, output: counts.output)))
    }
    return events
  }
}
