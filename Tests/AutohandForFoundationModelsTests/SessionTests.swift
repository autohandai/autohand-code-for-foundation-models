import Foundation
import FoundationModels
import Testing

@testable import AutohandForFoundationModels

@Generable
private struct StatusReport {
  var status: String
}

private struct Lookup: Tool {
  let name = "lookup"
  let description = "Look up a ticket title."
  @Generable struct Arguments { var ticket: String }
  func call(arguments: Arguments) async throws -> String { "Ticket \(arguments.ticket) is ready" }
}

private struct MockFailure: Error {}

/// A single fixture per session keeps concurrent test requests independent.
private final class Fixture: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    do {
      let url = try #require(request.url)
      #expect(request.httpMethod == "POST")
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
      #expect(url.path == "/v1/chat/completions")
      var body = request.httpBody ?? Data()
      if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
          let count = stream.read(&buffer, maxLength: buffer.count)
          if count < 0 { throw MockFailure() }
          if count == 0 { break }
          body.append(contentsOf: buffer.prefix(count))
        }
      }
      let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
      #expect(json["stream"] as? Bool == true)
      let messages = try #require(json["messages"] as? [[String: Any]])
      var deltas: [[String: Any]] = []
      var finish = "stop"
      switch url.host {
      case "text.invalid":
        #expect(json["model"] as? String == "fantail")
        #expect(messages.first?["role"] as? String == "system")
        if messages.last?["content"] as? String == "Continue" {
          #expect(
            messages.map { $0["role"] as? String } == ["system", "user", "assistant", "user"])
          #expect(messages[2]["content"] as? String == "Hello world")
        }
        deltas = [["content": "Hello "], ["content": "world"]]
      case "guided.invalid":
        #expect(json["model"] as? String == "moa")
        let tools = try #require(json["tools"] as? [[String: Any]])
        let function = try #require(tools.last?["function"] as? [String: Any])
        let name = try #require(function["name"] as? String)
        let schema = try #require(function["parameters"] as? [String: Any])
        #expect(schema["properties"] != nil)
        let choice = try #require(json["tool_choice"] as? [String: Any])
        #expect((choice["function"] as? [String: Any])?["name"] as? String == name)
        deltas = [
          [
            "tool_calls": [
              ["index": 0, "id": "c1", "function": ["name": name, "arguments": "{\"status\":"]]
            ]
          ],
          ["tool_calls": [["index": 0, "function": ["arguments": "\"ready\"}"]]]],
        ]
        finish = "tool_calls"
      case "tool.invalid":
        let role = messages.last?["role"] as? String
        if role == "tool" {
          #expect(messages.last?["tool_call_id"] as? String == "remote1")
          #expect((messages.last?["content"] as? String)?.contains("Ticket 123 is ready") == true)
          #expect(messages.dropLast().last?["tool_calls"] != nil)
          deltas = [["content": "Ticket ready"]]
        } else {
          let tools = try #require(json["tools"] as? [[String: Any]])
          #expect((tools.first?["function"] as? [String: Any])?["name"] as? String == "lookup")
          deltas = [
            [
              "tool_calls": [
                [
                  "index": 0, "id": "remote1",
                  "function": ["name": "lookup", "arguments": "{\"ticket\":\"123\"}"],
                ]
              ]
            ]
          ]
          finish = "tool_calls"
        }
      case "truncated.invalid":
        deltas = [["content": "Partial"]]
        finish = "length"
      default: throw MockFailure()
      }
      var wire = Data()
      func emit(_ event: [String: Any]) throws {
        wire.append(Data("data: ".utf8))
        wire.append(try JSONSerialization.data(withJSONObject: event))
        wire.append(Data("\n\n".utf8))
      }
      for delta in deltas { try emit(["choices": [["index": 0, "delta": delta]]]) }
      try emit(["choices": [["index": 0, "delta": [:], "finish_reason": finish]]])
      wire.append(Data("data: [DONE]\n\n".utf8))
      let response = try #require(
        HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: nil,
          headerFields: ["Content-Type": "text/event-stream"]))
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: wire)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }
  override func stopLoading() {}
}

private func model(_ model: AutohandModel, host: String) throws -> AutohandLanguageModel {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.protocolClasses = [Fixture.self]
  return AutohandLanguageModel(
    model: model, apiKey: "test-key",
    baseURL: try #require(URL(string: "https://\(host).invalid/v1")),
    session: URLSession(configuration: configuration))
}

@Test func streamsAndReplaysTranscript() async throws {
  let session = LanguageModelSession(
    model: try model(.fantail, host: "text"), instructions: "Be concise")
  var response = ""
  for try await snapshot in session.streamResponse(to: "Hello") { response = snapshot.content }
  #expect(response == "Hello world")
  let next = try await session.respond(to: "Continue")
  #expect(next.content == "Hello world")
}

@Test func guidedGeneration() async throws {
  let session = LanguageModelSession(model: try model(.moa, host: "guided"))
  let result = try await session.respond(to: "Return the status", generating: StatusReport.self)
  #expect(result.content.status == "ready")
}

@Test func invokesLocalToolAndContinues() async throws {
  let session = LanguageModelSession(model: try model(.moa, host: "tool"), tools: [Lookup()])
  let result = try await session.respond(to: "Look up ticket 123")
  #expect(result.content == "Ticket ready")
}

@Test func truncatedResponseFails() async throws {
  let session = LanguageModelSession(model: try model(.fantail, host: "truncated"))
  await #expect(throws: (any Error).self) { try await session.respond(to: "Answer") }
}
