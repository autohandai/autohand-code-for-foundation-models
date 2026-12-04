import Foundation
import FoundationModels
import Testing

@testable import AutohandForFoundationModels

private struct Echo: Tool {
  let name = "echo"
  let description = "Repeat a string."
  @Generable struct Arguments { var text: String }
  func call(arguments: Arguments) async throws -> String { arguments.text }
}

private final class OutputFixture: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    do {
      let url = try #require(request.url)
      let response = try #require(
        HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: nil,
          headerFields: ["Content-Type": "text/event-stream"]))
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      let chunks: [String]
      switch url.host {
      case "counts.invalid":
        chunks = [
          #"{"id":"chatcmpl-example","model":"moa","choices":[{"index":0,"delta":{"content":"Complete."},"finish_reason":"stop"}]}"#,
          #"{"choices":[],"usage":{"prompt_tokens":24,"completion_tokens":15,"prompt_tokens_details":{"cached_tokens":16},"completion_tokens_details":{"reasoning_tokens":9}}}"#,
        ]
      case "terminal-usage.invalid":
        chunks = [
          #"{"model":"fantail","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}"#,
          #"{"model":"fantail","choices":[{"index":0,"delta":{"content":"cobalt-47"},"finish_reason":null}]}"#,
          #"{"model":"fantail","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#,
          #"{"model":"fantail","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":0,"completion_tokens":0,"total_tokens":0,"prompt_tokens_details":{"cached_tokens":192}}}"#,
          #"{"model":"fantail","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":308,"completion_tokens":5,"total_tokens":313,"prompt_tokens_details":{"cached_tokens":192}}}"#,
        ]
      case "tool-id.invalid":
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
          stream.open()
          defer { stream.close() }
          var buffer = [UInt8](repeating: 0, count: 4096)
          while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
            if count == 0 { break }
            body.append(contentsOf: buffer.prefix(count))
          }
        }
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(payload["messages"] as? [[String: Any]])
        if messages.last?["role"] as? String == "tool" {
          chunks = [
            #"{"id":"chatcmpl-final","choices":[{"index":0,"delta":{"content":"Done."},"finish_reason":"stop"}]}"#
          ]
        } else {
          chunks = [
            #"{"id":"chatcmpl-tool","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"tool-x","function":{"name":"echo","arguments":"{\"text\":\"abc\"}"}}]},"finish_reason":"tool_calls"}]}"#
          ]
        }
      case "separate-reasoning.invalid":
        chunks = [
          #"{"choices":[{"index":0,"delta":{"content":"Complete."},"finish_reason":"stop"}]}"#,
          #"{"choices":[],"usage":{"input_tokens":7,"output_tokens":4,"total_tokens":20,"input_tokens_details":{"cached_tokens":2},"completion_tokens_details":{"reasoning_tokens":9}}}"#,
        ]
      case "refusal.invalid":
        chunks = [
          #"{"choices":[{"index":0,"delta":{"refusal":"I cannot "}}]}"#,
          #"{"choices":[{"index":0,"delta":{"refusal":"answer."},"finish_reason":"stop"}]}"#,
        ]
      case "wrong-model.invalid":
        chunks = [
          #"{"model":"fantail","choices":[{"index":0,"delta":{"content":"Different model"},"finish_reason":"stop"}]}"#
        ]
      default: throw URLError(.unsupportedURL)
      }
      let wire = (chunks + ["[DONE]"]).map { "data: " + $0 + "\n\n" }.joined()
      client?.urlProtocol(self, didLoad: Data(wire.utf8))
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }
  override func stopLoading() {}
}

private func session(_ host: String, model: AutohandModel = .moa, tools: [any Tool] = []) throws
  -> LanguageModelSession
{
  let config = URLSessionConfiguration.ephemeral
  config.protocolClasses = [OutputFixture.self]
  let endpoint = try #require(URL(string: "https://\(host).invalid/v1"))
  return LanguageModelSession(
    model: AutohandLanguageModel(
      model: model, apiKey: "fixture",
      baseURL: endpoint, session: URLSession(configuration: config)), tools: tools)
}

@Test func readsDetailedProviderTokenUsage() async throws {
  let response = try await session("counts").respond(to: "Count tokens.")
  #expect(response.usage.input.totalTokenCount == 24)
  #expect(response.usage.input.cachedTokenCount == 16)
  #expect(response.usage.output.totalTokenCount == 15)
  #expect(response.usage.output.reasoningTokenCount == 9)
}

@Test func preservesCompletionIDInNativeTranscript() async throws {
  let response = try await session("counts").respond(to: "Correlate with the completion.")
  guard case .response(let entry) = response.transcriptEntries.last else {
    Issue.record("Missing final transcript response")
    return
  }
  let completion = try #require(entry.metadata["autohand.completionID"])
  #expect(try completion.value(String.self) == "chatcmpl-example")
}

@Test func fragmentedRefusalIsAvailableAsNativeError() async throws {
  do {
    _ = try await session("refusal").respond(to: "Read status.")
    Issue.record("The refused request succeeded")
  } catch LanguageModelError.refusal(let refusal) {
    #expect(try await refusal.explanation.content == "I cannot answer.")
  }
}

@Test func rejectsExplicitCrossModelReply() async throws {
  await #expect(throws: AutohandGenerationError.modelMismatch) {
    try await session("wrong-model").respond(to: "Use Moa.")
  }
}

private func newReducer() throws -> TurnOutput {
  let request = LanguageModelExecutorGenerationRequest(
    id: UUID(), transcript: Transcript(), enabledTools: [], generationOptions: .init(),
    contextOptions: .init(), metadata: [:])
  return TurnOutput(turn: try TurnRequest(request, model: .moa))
}

@Test func boundsToolCallMemoryAcrossFrames() throws {
  var output = try newReducer()
  let arguments = String(repeating: "é", count: 512 * 1024)
  let record: [String: Any] = [
    "choices": [
      [
        "index": 0,
        "delta": [
          "tool_calls": [
            ["index": 0, "function": ["arguments": arguments]]
          ]
        ],
      ]
    ]
  ]
  let fragment = try JSONSerialization.data(withJSONObject: record)
  for _ in 0..<4 { _ = try output.receive(fragment) }
  #expect(throws: AutohandGenerationError.toolCallLimit) { try output.receive(fragment) }
}

@Test func boundsParallelCallIndices() throws {
  var output = try newReducer()
  #expect(throws: AutohandGenerationError.toolCallLimit) {
    try output.receive(
      Data(#"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":128,"id":"x"}]}}]}"#.utf8))
  }
}

@Test func toolAndFinalAnswerHaveIndependentCompletionIDs() async throws {
  let session = try session("tool-id", tools: [Echo()])
  let result = try await session.respond(to: "Echo abc.")
  let calls = result.transcriptEntries.compactMap { entry -> Transcript.ToolCalls? in
    guard case .toolCalls(let calls) = entry else { return nil }
    return calls
  }
  let call = try #require(calls.first?.first)
  #expect(try call.metadata["autohand.completionID"]?.value(String.self) == "chatcmpl-tool")
  guard case .response(let reply) = result.transcriptEntries.last else {
    Issue.record("Missing response after tool execution")
    return
  }
  #expect(try reply.metadata["autohand.completionID"]?.value(String.self) == "chatcmpl-final")
}

@Test func includesSeparatelyReportedReasoningExactlyOnce() async throws {
  let response = try await session("separate-reasoning").respond(to: "Count tokens.")
  #expect(response.usage.input.cachedTokenCount == 2)
  #expect(response.usage.output.reasoningTokenCount == 9)
  #expect(response.usage.output.totalTokenCount == 13)
  #expect(response.usage.totalTokenCount == 20)
}

@Test func usesFinalUsageFromRepeatedTerminalChoice() async throws {
  let response = try await session("terminal-usage", model: .fantail).respond(to: "Which word?")
  #expect(response.content == "cobalt-47")
  #expect(response.usage.input.totalTokenCount == 308)
  #expect(response.usage.input.cachedTokenCount == 192)
  #expect(response.usage.output.totalTokenCount == 5)
}
