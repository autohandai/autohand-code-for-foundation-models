import Foundation
import FoundationModels
import Testing

@testable import AutohandForFoundationModels

private func turn(
  model: AutohandModel = .moa,
  options: GenerationOptions = GenerationOptions(),
  context: ContextOptions = ContextOptions()
) throws -> TurnRequest {
  try TurnRequest(
    .init(
      id: UUID(), transcript: Transcript(), enabledTools: [],
      generationOptions: options, contextOptions: context, metadata: [:]), model: model)
}

@Test func preservesExplicitGenerationOptions() throws {
  let request = try turn(
    options: GenerationOptions(
      samplingMode: .random(probabilityThreshold: 0.7),
      temperature: 0.2, maximumResponseTokens: 512),
    context: ContextOptions(reasoningLevel: .moderate))
  let body = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
  #expect(body["top_p"] as? Double == 0.7)
  #expect(body["temperature"] as? Double == 0.2)
  #expect(body["max_tokens"] as? Int == 512)
  #expect(body["reasoning_effort"] as? String == "high")
  #expect(body["tools"] == nil)
}

@Test func rejectsUnsupportedOptions() {
  #expect(throws: AutohandGenerationError.unsupportedOption("sampling seeds")) {
    try turn(options: GenerationOptions(samplingMode: .random(top: 12, seed: 42)))
  }
  #expect(throws: AutohandGenerationError.unsupportedOption("reasoning levels on Fantail")) {
    try turn(model: .fantail, context: ContextOptions(reasoningLevel: .deep))
  }
}

@Test func terminalValidationRejectsIncompleteOrUnrequestedCalls() throws {
  let request = try turn()
  var output = TurnOutput(turn: request)
  #expect(throws: AutohandGenerationError.invalidResponse) { try output.complete() }
  let bytes = Data(
    #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c","function":{"name":"unregistered","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#
      .utf8)
  _ = try output.receive(bytes)
  #expect(throws: AutohandGenerationError.invalidResponse) { try output.complete() }
  #expect(throws: AutohandGenerationError.invalidResponse) { try output.receive(bytes) }
}

@Test func streamFailuresExcludeUpstreamDetails() throws {
  var output = TurnOutput(turn: try turn())
  #expect(throws: AutohandGenerationError.upstreamFailure) {
    try output.receive(Data(#"{"error":{"message":"sensitive data"}}"#.utf8))
  }
  #expect(throws: AutohandGenerationError.invalidResponse) {
    try output.receive(Data("invalid JSON".utf8))
  }
}
@Test func requiredApplicationToolCannotBeReplacedBySchemaFunction() throws {
  let schema = GenerationSchema(type: String.self, anyOf: ["ready", "pending"])
  let request = LanguageModelExecutorGenerationRequest(
    id: UUID(), transcript: Transcript(),
    enabledTools: [.init(name: "lookup", description: "Read the status.", parameters: schema)],
    schema: schema, generationOptions: .init(toolCallingMode: .required),
    contextOptions: .init(), metadata: [:])
  let body = try #require(
    JSONSerialization.jsonObject(with: TurnRequest(request, model: .moa).body) as? [String: Any])
  let tools = try #require(body["tools"] as? [[String: Any]])
  let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
  #expect(names == ["lookup"])
}

@Test func terminalUsageCannotChangeTheFinishOrAppendContent() throws {
  let stop = Data(
    #"{"choices":[{"index":0,"delta":{"content":"Done"},"finish_reason":"stop"}]}"#.utf8)
  for choice in [
    #"{"index":0,"delta":{"content":"late"},"finish_reason":"stop"}"#,
    #"{"index":0,"delta":{"refusal":"late"},"finish_reason":"stop"}"#,
    #"{"index":0,"delta":{"tool_calls":[{"index":0}]},"finish_reason":"stop"}"#,
    #"{"index":0,"delta":{},"finish_reason":"length"}"#,
    #"{"index":1,"delta":{},"finish_reason":"stop"}"#,
  ] {
    var output = TurnOutput(turn: try turn())
    _ = try output.receive(stop)
    let frame = Data(
      "{\"choices\":[\(choice)],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1}}".utf8)
    #expect(throws: AutohandGenerationError.invalidResponse) { try output.receive(frame) }
  }
}
