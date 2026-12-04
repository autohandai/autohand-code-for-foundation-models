import Foundation
import Testing

@testable import ModelWorkbench

@MainActor
struct WorkbenchTests {
  @Test func cliLoginUsesTheSignedInAccount() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(
      #"{"auth":{"token":"mock-auth-only"},"autohandai":{"accountToken":"older","apiKey":"unrelated"},"api":{"accountId":"team-example"}}"#
        .utf8
    ).write(to: url)
    let workbench = Workbench()
    workbench.useCLILogin(configURL: url, accountOverride: nil)
    workbench.prompt = "Hello"
    #expect(workbench.usingCLILogin && workbench.canSend)
    #expect(workbench.key.isEmpty)
    workbench.disconnectCLI()
    #expect(!workbench.canSend)
    try Data(#"{"autohandai":{"apiKey":"unrelated"}}"#.utf8).write(to: url)
    workbench.useCLILogin(configURL: url, accountOverride: nil)
    #expect(!workbench.canSend)
    #expect(workbench.problem != nil)
  }

  @Test func startsInLiveChatWithAnEmptyComposer() {
    let workbench = Workbench()
    #expect(workbench.connection == .hosted)
    #expect(workbench.format == .text)
    #expect(workbench.prompt.isEmpty)
  }

  @Test func fixtureRunsBothFoundationModelsPaths() async throws {
    let workbench = Workbench()
    workbench.connection = .fixture
    workbench.prompt = Workbench.sample
    await workbench.generate()
    #expect(workbench.entries.last?.answer.contains("signing") == true)
    workbench.format = .structured
    workbench.prompt = Workbench.sample
    await workbench.generate()
    #expect(workbench.entries.count == 2)
    #expect(workbench.entries.last?.summary?.decision == "Hold for signing")
    #expect(workbench.problem == nil)
    #expect(workbench.entries.last?.receipt?.completionID == "chatcmpl-fixture-fantail")
    #expect(workbench.entries.last?.receipt?.cachedTokens == 16)
    #expect(workbench.entries.last?.receipt?.inputTokens == 68)
    workbench.outputCap = 256
    #expect(workbench.entries.isEmpty)
    workbench.prompt = Workbench.sample
    await workbench.generate()
    #expect(workbench.entries.last?.summary != nil)
  }

  @Test func hostedModeUsesTheAutohandEndpoint() async {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HostedProbe.self]
    let workbench = Workbench(hostedSession: URLSession(configuration: configuration))
    workbench.connection = .hosted
    workbench.outputCap = 256
    workbench.key = "mock-auth-only"
    workbench.prompt = "Remember the word kumquat."
    await workbench.generate()
    #expect(workbench.prompt.isEmpty)
    #expect(workbench.entries.count == 1)
    #expect(workbench.problem == nil)
    #expect(workbench.entries.last?.answer == "I will remember kumquat.")
    workbench.prompt = "Which word did I give you?"
    await workbench.generate()
    #expect(workbench.problem == nil)
    #expect(workbench.entries.map(\.answer) == ["I will remember kumquat.", "Kumquat."])
    #expect(workbench.prompt.isEmpty)
  }

  @Test func hostedModeRequiresAnExplicitKey() async {
    let workbench = Workbench()
    workbench.connection = .hosted
    workbench.prompt = Workbench.sample
    #expect(!workbench.canSend)
    await workbench.generate()
    #expect(workbench.entries.isEmpty)
    #expect(workbench.problem == nil)
  }
}

private final class HostedProbe: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    #expect(request.url?.absoluteString == "https://api.autohand.ai/v1/chat/completions")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer mock-auth-only")
    let body = try? JSONSerialization.jsonObject(with: request.workbenchBody()) as? [String: Any]
    #expect(body?["max_tokens"] as? Int == 256)
    guard let url = request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "text/event-stream"])
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    let messages = (body?["messages"] as? [[String: Any]] ?? []).filter {
      $0["role"] as? String != "system"
    }
    let roles = messages.compactMap { $0["role"] as? String }
    let contents = messages.compactMap { $0["content"] as? String }
    let answer: String
    if messages.count == 1 {
      #expect(roles == ["user"])
      #expect(contents == ["Remember the word kumquat."])
      answer = "I will remember kumquat."
    } else {
      #expect(roles == ["user", "assistant", "user"])
      #expect(
        contents == [
          "Remember the word kumquat.", "I will remember kumquat.", "Which word did I give you?",
        ])
      answer = "Kumquat."
    }
    let chunk =
      #"{"choices":[{"index":0,"delta":{"content":"\#(answer)"},"finish_reason":"stop"}]}"#
    client?.urlProtocol(self, didLoad: Data("data: \(chunk)\n\ndata: [DONE]\n\n".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
