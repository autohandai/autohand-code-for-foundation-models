import CoreGraphics
import Foundation
import FoundationModels
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import AutohandForFoundationModels

private func makeRequest(_ transcript: Transcript = Transcript(), maxTokens: Int? = nil)
  -> LanguageModelExecutorGenerationRequest
{
  .init(
    id: UUID(), transcript: transcript, enabledTools: [],
    generationOptions: .init(maximumResponseTokens: maxTokens), contextOptions: .init(),
    metadata: [:])
}

private func payload(
  _ request: LanguageModelExecutorGenerationRequest, policy: AutohandRequestPolicy = .init()
) throws -> [String: Any] {
  let turn = try TurnRequest(request, model: .fantail, policy: policy)
  return try #require(JSONSerialization.jsonObject(with: turn.body) as? [String: Any])
}

private func requestWith(_ attachment: Transcript.Attachment)
  -> LanguageModelExecutorGenerationRequest
{
  makeRequest(
    Transcript(entries: [.prompt(.init(segments: [.attachment(.init(content: attachment))]))]))
}

@Test func tokenBudgetDefaultsAndClampsPerTurn() throws {
  let cap = AutohandRequestPolicy(maximumOutputTokens: 100)
  #expect(try payload(makeRequest(), policy: cap)["max_tokens"] as? Int == 100)
  #expect(try payload(makeRequest(maxTokens: 90), policy: cap)["max_tokens"] as? Int == 90)
  #expect(try payload(makeRequest(maxTokens: 150), policy: cap)["max_tokens"] as? Int == 100)
  #expect(try payload(makeRequest())["max_tokens"] == nil)
  #expect(throws: AutohandRequestError.invalidOutputBudget) {
    try payload(makeRequest(), policy: .init(maximumOutputTokens: 0))
  }
}

@Test func jpegPolicyDownsamplesAndPreservesAspectRatio() throws {
  let bitmap = try #require(
    CGContext(
      data: nil, width: 8, height: 4, bitsPerComponent: 8,
      bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let request = requestWith(.image(.init(try #require(bitmap.makeImage()))))
  let body = try payload(
    request, policy: .init(imageEncoding: .jpeg(maximumDimension: 4, quality: 0.8)))
  let messages = try #require(body["messages"] as? [[String: Any]])
  let parts = try #require(messages.last?["content"] as? [[String: Any]])
  let uri = try #require((parts.first?["image_url"] as? [String: String])?["url"])
  let prefix = "data:image/jpeg;base64,"
  #expect(uri.hasPrefix(prefix))
  let bytes = try #require(Data(base64Encoded: String(uri.dropFirst(prefix.count))))
  let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
  #expect(CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString)
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(image.width == 4 && image.height == 2)
  #expect(throws: AutohandRequestError.invalidImageEncoding) {
    try payload(request, policy: .init(imageEncoding: .jpeg(maximumDimension: 0, quality: 2)))
  }
}

@available(macOS 27.2, iOS 27.2, watchOS 27.2, visionOS 27.2, *)
@Test func utf8AttachmentsAdvertiseOnlyTextAndPreserveUnicode() async throws {
  let model = AutohandLanguageModel(model: .moa, apiKey: "unused")
  #expect(try await model.supportsDataAttachmentType(.utf8PlainText))
  #expect(try await !model.supportsDataAttachmentType(.pdf))
  let note = "Tūī\n第二行"
  let text = requestWith(.data(.init(contentType: .utf8PlainText, content: Data(note.utf8))))
  let messages = try #require(try payload(text)["messages"] as? [[String: Any]])
  #expect(messages.first?["content"] as? String == note)
  let invalid = requestWith(.data(.init(contentType: .plainText, content: Data([0xff]))))
  #expect(throws: LanguageModelError.self) { try payload(invalid) }
}

@Test func restoredToolOutputsMustMatchOneOutstandingCall() throws {
  let call = Transcript.ToolCall(id: "a", toolName: "calendar", arguments: .init(properties: [:]))
  let callEntry = Transcript.Entry.toolCalls(.init([call]))
  let result = Transcript.Entry.toolOutput(.init(id: "a", toolName: "calendar", segments: []))
  _ = try payload(makeRequest(Transcript(entries: [callEntry, result])))
  let mismatch = Transcript.Entry.toolOutput(.init(id: "a", toolName: "other", segments: []))
  for entries in [
    [result], [callEntry], [callEntry, result, result], [callEntry, mismatch],
    [callEntry, callEntry, result],
  ] {
    #expect(throws: AutohandRequestError.invalidToolHistory) {
      try payload(makeRequest(Transcript(entries: entries)))
    }
  }
}

private actor Issuer {
  private(set) var issued = 0
  func next() -> String {
    issued += 1
    return "token-\(issued)"
  }
}

private final class BearerEcho: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url, let bearer = request.value(forHTTPHeaderField: "Authorization"),
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "text/event-stream"])
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    let body =
      "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(bearer)\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@Test func fetchesFreshCredentialsBeforeEverySessionTurn() async throws {
  let config = URLSessionConfiguration.ephemeral
  config.protocolClasses = [BearerEcho.self]
  let issuer = Issuer()
  let model = AutohandLanguageModel(
    model: .fantail, baseURL: try #require(URL(string: "https://test.invalid/v1")),
    session: URLSession(configuration: config), tokenProvider: { await issuer.next() })
  let session = LanguageModelSession(model: model)
  #expect(try await session.respond(to: "first").content == "Bearer token-1")
  #expect(try await session.respond(to: "second").content == "Bearer token-2")
  #expect(await issuer.issued == 2)
}

@Test func invalidCredentialFailsBeforeNetwork() async {
  let config = URLSessionConfiguration.ephemeral
  config.protocolClasses = [BearerEcho.self]
  let model = AutohandLanguageModel(
    model: .moa, session: URLSession(configuration: config), tokenProvider: { " " })
  await #expect(throws: AutohandRequestError.invalidCredential) {
    try await LanguageModelSession(model: model).respond(to: "Hello")
  }
}

@available(macOS 27.2, iOS 27.2, watchOS 27.2, visionOS 27.2, *)
private struct AttachedNote: DataAttachmentRepresentable {
  let transcriptRepresentation: Transcript.DataAttachment
  init(_ attachment: Transcript.DataAttachment) throws { transcriptRepresentation = attachment }
}

@available(macOS 27.2, iOS 27.2, watchOS 27.2, visionOS 27.2, *)
@Test func sessionAcceptsTextNoteAsAUserAttachment() async throws {
  let config = URLSessionConfiguration.ephemeral
  config.protocolClasses = [BearerEcho.self]
  let model = AutohandLanguageModel(
    model: .moa, apiKey: "note",
    session: URLSession(configuration: config))
  let session = LanguageModelSession(model: model)
  let note = try AttachedNote(
    .init(contentType: .utf8PlainText, content: Data("Build 42 passed".utf8)))
  let prompt = Prompt {
    "Summarize the attached note."
    Attachment(note)
  }
  let response = try await session.respond(to: prompt)
  #expect(response.content == "Bearer note")
}
