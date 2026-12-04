import Foundation

/// A local loopback substitute for the hosted SSE endpoint. This URLSession
/// installs this protocol only in fixture mode. Nothing leaves the process.
final class FixtureTransport: URLProtocol, @unchecked Sendable {
  static let endpoint = URL(string: "https://fixture.invalid/v1")!

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    do {
      guard let url = request.url, url.host == Self.endpoint.host,
        url.path == "/v1/chat/completions",
        request.httpMethod == "POST"
      else { throw URLError(.badURL) }
      let body = try JSONDecoder().decode(Completion.self, from: request.workbenchBody())
      guard ["fantail", "moa"].contains(body.model), [256, 512, 1024].contains(body.max_tokens)
      else { throw URLError(.badServerResponse) }
      var events = Data()
      func append(_ delta: [String: Any], finish: String? = nil) throws {
        var choice: [String: Any] = ["index": 0, "delta": delta]
        if let finish { choice["finish_reason"] = finish }
        events.append(Data("data: ".utf8))
        events.append(
          try JSONSerialization.data(withJSONObject: [
            "id": "chatcmpl-fixture-\(body.model)", "model": body.model, "choices": [choice],
          ]))
        events.append(Data("\n\n".utf8))
      }
      if let function = body.tools?.first?.function {
        let fields = [
          "decision": "Hold for signing", "evidence": "The macOS smoke test passed.",
          "nextCheck": "Verify the signature on the release artifact, then run Gatekeeper.",
        ]
        let arguments = try JSONSerialization.data(withJSONObject: fields)
        try append([
          "tool_calls": [
            [
              "index": 0, "id": "fixture-summary", "type": "function",
              "function": [
                "name": function.name, "arguments": String(decoding: arguments, as: UTF8.self),
              ],
            ]
          ]
        ])
        try append([:], finish: "tool_calls")
      } else {
        try append(["content": "Hold the release until signing is verified. "])
        try append([
          "content":
            "The macOS smoke test passed. Check the signature on the release artifact and run Gatekeeper before shipping."
        ])
        try append([:], finish: "stop")
      }
      let usage: [String: Any] = [
        "choices": [],
        "usage": [
          "prompt_tokens": 68, "completion_tokens": 32,
          "prompt_tokens_details": ["cached_tokens": 16],
        ],
      ]
      events.append(Data("data: ".utf8))
      events.append(try JSONSerialization.data(withJSONObject: usage))
      events.append(Data("\n\n".utf8))
      events.append(Data("data: [DONE]\n\n".utf8))
      guard
        let response = HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "text/event-stream"])
      else { throw URLError(.badServerResponse) }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: events)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}

  private struct Completion: Decodable {
    struct Tool: Decodable {
      struct Function: Decodable { let name: String }
      let function: Function
    }
    let model: String
    let max_tokens: Int
    let tools: [Tool]?
  }

}

extension URLRequest {
  /// URLProtocol can receive either a Data body or a streamed body from URLSession.
  func workbenchBody() throws -> Data {
    if let data = httpBody { return data }
    guard let stream = httpBodyStream else { throw URLError(.badURL) }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var bytes = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = stream.read(&bytes, maxLength: bytes.count)
      if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
      if count == 0 { return data }
      data.append(contentsOf: bytes.prefix(count))
    }
  }
}
