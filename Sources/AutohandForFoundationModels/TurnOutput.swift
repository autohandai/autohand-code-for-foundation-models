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
      var tool_calls: [Tool]?
    }
    var index: Int
    var delta: Delta
    var finish_reason: String?
  }
  struct UpstreamError: Decodable {}
  struct Usage: Decodable {
    var prompt_tokens: Int
    var completion_tokens: Int
  }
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
    if let counts = chunk.usage { usage = counts }
    if chunk.choices?.isEmpty == true, chunk.usage != nil { return nil }
    guard let choices = chunk.choices, choices.count == 1, let choice = choices.first,
      choice.index == 0, finish == nil
    else { throw AutohandGenerationError.invalidResponse }
    for fragment in choice.delta.tool_calls ?? [] {
      guard fragment.index >= 0, fragment.type == nil || fragment.type == "function" else {
        throw AutohandGenerationError.invalidResponse
      }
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
      if !turn.guided { return text }
    }
    return nil
  }

  func complete() throws -> [LanguageModelExecutorGenerationChannel.Event] {
    typealias Event = LanguageModelExecutorGenerationChannel.Event
    var events: [Event] = []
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
        }
      }
    case "length": throw AutohandGenerationError.outputLimit
    case "content_filter":
      throw LanguageModelError.guardrailViolation(
        .init(debugDescription: "The upstream service filtered this response."))
    default: throw AutohandGenerationError.invalidResponse
    }
    if let usage {
      let input = LanguageModelExecutorGenerationChannel.Usage.Input(
        totalTokenCount: usage.prompt_tokens, cachedTokenCount: 0)
      let output = LanguageModelExecutorGenerationChannel.Usage.Output(
        totalTokenCount: usage.completion_tokens, reasoningTokenCount: 0)
      let endsWithTool = calls.values.contains { $0.name != TurnRequest.schemaTool }
      events.append(
        endsWithTool
          ? .toolCalls(action: .updateUsage(input: input, output: output))
          : .response(action: .updateUsage(input: input, output: output)))
    }
    return events
  }
}
