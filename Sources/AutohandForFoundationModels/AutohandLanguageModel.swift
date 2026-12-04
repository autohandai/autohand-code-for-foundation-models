import AutohandInference
import Foundation
import FoundationModels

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
  let client: AutohandInferenceClient

  /// Pass a local developer key or a token issued by your own authenticated HTTPS proxy.
  public init(
    model: AutohandModel, apiKey: String, baseURL: URL = URL(string: "https://api.autohand.ai/v1")!,
    session: URLSession = .shared
  ) {
    self.model = model
    self.client = AutohandInferenceClient(apiKey: apiKey, baseURL: baseURL, session: session)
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
  case unsupportedOption(String)
  case invalidToolDefinitions
  case upstreamFailure

  public var errorDescription: String? {
    switch self {
    case .invalidResponse: "The model returned an incomplete or unexpected response."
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
    let turn = try TurnRequest(request, model: model.model)
    var output = TurnOutput(turn: turn)
    do {
      for try await event in model.client.streamChat(request: turn.body) {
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
