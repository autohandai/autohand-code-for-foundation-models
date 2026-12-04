import AutohandForFoundationModels
import Foundation
import FoundationModels
import Observation

enum Connection: String, CaseIterable {
  case fixture = "Local fixture"
  case hosted = "Autohand API"
}
enum OutputFormat: String, CaseIterable {
  case text = "Text"
  case structured = "Structured"
}

@Generable
struct ReleaseSummary {
  @Guide(description: "A short release decision.") var decision: String
  @Guide(description: "What has already been verified.") var evidence: String
  @Guide(description: "The next check to perform.") var nextCheck: String
}

struct Exchange: Identifiable {
  let id = UUID()
  let prompt: String
  let model: AutohandModel
  let format: OutputFormat
  var answer = ""
  var summary: ReleaseSummary?
  var receipt: Receipt?
}

struct Receipt {
  let completionID: String?
  let inputTokens: Int
  let cachedTokens: Int
  let outputTokens: Int

  init(entries: ArraySlice<Transcript.Entry>, usage: LanguageModelSession.Usage) {
    if case .response(let entry) = entries.last {
      completionID = try? entry.metadata["autohand.completionID"]?.value(String.self)
    } else {
      completionID = nil
    }
    inputTokens = usage.input.totalTokenCount
    cachedTokens = usage.input.cachedTokenCount
    outputTokens = usage.output.totalTokenCount
  }
}

@MainActor @Observable
final class Workbench {
  static let sample =
    "The macOS smoke test passed. Release signing is pending. What should we do next?"
  var connection = Connection.fixture { didSet { reset() } }
  var model = AutohandModel.fantail { didSet { reset() } }
  var format = OutputFormat.text
  var outputCap = 512 { didSet { reset() } }
  var key = "" { didSet { reset() } }
  var prompt = sample
  private(set) var entries: [Exchange] = []
  private(set) var isWorking = false
  private(set) var problem: String?
  private var session: LanguageModelSession?
  private let hostedSession: URLSession

  init(hostedSession: URLSession = .shared) { self.hostedSession = hostedSession }

  var canSend: Bool {
    !isWorking && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (connection == .fixture || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }

  func reset() {
    session = nil
    entries.removeAll()
    problem = nil
  }

  func generate() async {
    guard canSend else { return }
    isWorking = true
    defer { isWorking = false }
    problem = nil
    let chat = session ?? makeSession()
    session = chat
    let index = entries.endIndex
    let message = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    entries.append(Exchange(prompt: message, model: model, format: format))
    do {
      switch format {
      case .text:
        for try await snapshot in chat.streamResponse(to: message) {
          entries[index].answer = snapshot.content
          entries[index].receipt = Receipt(
            entries: snapshot.transcriptEntries, usage: snapshot.usage)
        }
      case .structured:
        let result = try await chat.respond(to: message, generating: ReleaseSummary.self)
        entries[index].summary = result.content
        entries[index].receipt = Receipt(entries: result.transcriptEntries, usage: result.usage)
      }
    } catch {
      problem = error is CancellationError ? "Generation stopped." : error.localizedDescription

    }
  }

  private func makeSession() -> LanguageModelSession {
    let backend: AutohandLanguageModel
    let policy = AutohandRequestPolicy(maximumOutputTokens: outputCap)
    switch connection {
    case .fixture:
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [FixtureTransport.self]
      backend = AutohandLanguageModel(
        model: model, apiKey: "local-fixture", baseURL: FixtureTransport.endpoint,
        session: URLSession(configuration: configuration), requestPolicy: policy)
    case .hosted:
      backend = AutohandLanguageModel(
        model: model, apiKey: key, session: hostedSession, requestPolicy: policy)
    }
    return LanguageModelSession(
      model: backend, instructions: "Help an engineer prepare a release. Keep answers concise.")
  }
}
