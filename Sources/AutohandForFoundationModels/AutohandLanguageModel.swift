import AutohandInference
import Foundation
import FoundationModels
import UniformTypeIdentifiers

/// Hosted Autohand models exposed through Apple's Foundation Models framework.
public enum AutohandModel: String, CaseIterable, Sendable {
  case fantail
  case moa
}

/// A remote model for a Foundation Models session. Each turn uses the Autohand Swift SDK.
public struct AutohandLanguageModel: LanguageModel {
  public typealias Executor = AutohandExecutor

  /// The exact model identifier sent on every request.
  public let model: AutohandModel
  /// Reusable request limits and attachment encoding for this model.
  public let requestPolicy: AutohandRequestPolicy
  private let baseURL: URL
  private let session: URLSession
  private let tokenProvider: @Sendable () async throws -> String

  /// Pass a local developer key or a stable token for a trusted HTTPS proxy.
  public init(
    model: AutohandModel, apiKey: String, baseURL: URL = URL(string: "https://api.autohand.ai/v1")!,
    session: URLSession = .shared, requestPolicy: AutohandRequestPolicy = .init()
  ) {
    self.init(
      model: model, baseURL: baseURL, session: session, requestPolicy: requestPolicy,
      tokenProvider: { apiKey })
  }

  /// Resolve a fresh bearer token immediately before each remote request, including tool follow-ups.
  /// A throwing token provider aborts the turn before any HTTP request is sent.
  public init(
    model: AutohandModel, baseURL: URL = URL(string: "https://api.autohand.ai/v1")!,
    session: URLSession = .shared, requestPolicy: AutohandRequestPolicy = .init(),
    tokenProvider: @escaping @Sendable () async throws -> String
  ) {
    self.model = model
    self.baseURL = baseURL
    self.session = session
    self.requestPolicy = requestPolicy
    self.tokenProvider = tokenProvider
  }

  func authenticatedClient() async throws -> AutohandInferenceClient {
    guard baseURL.scheme?.lowercased() == "https" else {
      throw AutohandInferenceError.insecureEndpoint
    }
    try Task.checkCancellation()
    let token = try await tokenProvider()
    try Task.checkCancellation()
    guard !token.isEmpty,
      token.unicodeScalars.allSatisfy({ $0.isASCII && (33...126).contains($0.value) })
    else {
      throw AutohandRequestError.invalidCredential
    }
    return AutohandInferenceClient(apiKey: token, baseURL: baseURL, session: session)
  }

  /// UTF-8 plain-text attachments are converted to text in the user message.
  @available(macOS 27.2, iOS 27.2, visionOS 27.2, watchOS 27.2, *)
  public func supportsDataAttachmentType(_ type: UTType) async throws -> Bool {
    AutohandRequestPolicy.acceptsUTF8(type)
  }

  /// A stateless executor can serve sessions without retaining credentials or transcript content.
  public var executorConfiguration: AutohandExecutor.Configuration { .standard }

  /// Both models accept image prompts, schema-guided output, and local tools.
  public var capabilities: LanguageModelCapabilities {
    LanguageModelCapabilities([.vision, .guidedGeneration, .toolCalling])
  }
}

/// Errors that an application can distinguish from SDK transport and framework errors.
public enum AutohandGenerationError: Error, LocalizedError, Equatable {
  case invalidResponse
  case outputLimit
  case modelMismatch
  case toolCallLimit
  case unsupportedOption(String)
  case invalidToolDefinitions
  case upstreamFailure

  public var errorDescription: String? {
    switch self {
    case .invalidResponse: "The model returned an incomplete or unexpected response."
    case .modelMismatch: "The inference endpoint returned a different model than requested."
    case .toolCallLimit: "The pending tool calls exceeded the client’s count or byte limit."
    case .outputLimit: "The response reached its output token limit before completion."
    case .unsupportedOption(let option): "The Autohand adapter does not support \(option)."
    case .invalidToolDefinitions:
      "Tool names must be unique and may not use the reserved autohand_structured_response name."
    case .upstreamFailure: "The inference service reported an error while streaming."
    }
  }
}

/// The Foundation Models executor. Create a LanguageModelSession to drive it.
public struct AutohandExecutor: LanguageModelExecutor {
  public enum Configuration: Hashable, Sendable { case standard }
  public init(configuration: Configuration) {}

  public func respond(
    to request: LanguageModelExecutorGenerationRequest, model: AutohandLanguageModel,
    streamingInto channel: LanguageModelExecutorGenerationChannel
  ) async throws {
    try Task.checkCancellation()
    let turn = try TurnRequest(request, model: model.model, policy: model.requestPolicy)
    let client = try await model.authenticatedClient()
    var output = TurnOutput(turn: turn)
    do {
      for try await event in client.streamChat(request: turn.body) {
        try Task.checkCancellation()
        if let text = try output.receive(event) {
          await channel.send(.response(action: .appendText(text, tokenCount: 0)))
        }
      }
      try Task.checkCancellation()
      for event in try output.complete() {
        try Task.checkCancellation()
        await channel.send(event)
      }
    } catch AutohandInferenceError.httpStatus(429) {
      throw LanguageModelError.rateLimited(
        .init(resetDate: nil, debugDescription: "Autohand API rate limit."))
    } catch AutohandInferenceError.transport(.timedOut) {
      throw LanguageModelError.timeout(
        .init(debugDescription: "The Autohand API request timed out."))
    }
  }
}
