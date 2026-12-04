import AutohandForFoundationModels
import Foundation
import FoundationModels
import Observation

enum Connection: String, CaseIterable {
  case hosted = "Autohand API"
  case fixture = "Local fixture"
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
  var connection = Connection.hosted { didSet { reset() } }
  var model = AutohandModel.fantail { didSet { reset() } }
  var format = OutputFormat.text
  var outputCap = 512 { didSet { reset() } }
  var key = "" { didSet { reset() } }
  var prompt = ""
  private var cliToken: String?
  private var cliAccountID: String?
  private(set) var entries: [Exchange] = []
  private(set) var isWorking = false
  private(set) var problem: String?
  private var session: LanguageModelSession?
  private let hostedSession: URLSession

  init(key: String = "", hostedSession: URLSession = .shared) {
    self.key = key
    self.hostedSession = hostedSession
  }

  var usingCLILogin: Bool { cliToken != nil }
  var hasCredential: Bool {
    usingCLILogin || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Read the saved account login only when the user selects this connection.
  func useCLILogin(
    configURL: URL? = nil,
    accountOverride: String? = ProcessInfo.processInfo.environment["AUTOHAND_ACCOUNT_ID"]
  ) {
    let env = ProcessInfo.processInfo.environment
    let directory =
      env["AUTOHAND_HOME"].map { URL(filePath: $0) }
      ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".autohand")
    let url =
      configURL ?? env["AUTOHAND_CONFIG"].map { URL(filePath: $0) }
      ?? directory.appending(path: "config.json")
    do {
      let config = try JSONDecoder().decode(CLILogin.self, from: Data(contentsOf: url))
      guard
        let token = [config.auth?.token, config.autohandai?.accountToken]
          .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: {
            !$0.isEmpty
          })
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      reset()
      key = ""
      cliToken = token
      cliAccountID = [accountOverride, config.api?.accountId]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    } catch {
      problem =
        "Couldn’t load a CLI account from the JSON configuration. Sign in with Autohand Code or enter a Console API key."
    }
  }

  func disconnectCLI() {
    cliToken = nil
    cliAccountID = nil
    reset()
  }

  var canSend: Bool {
    !isWorking
      && (connection == .fixture
        || (hasCredential && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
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
    let message =
      connection == .fixture ? Self.sample : prompt.trimmingCharacters(in: .whitespacesAndNewlines)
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
      if connection == .hosted { prompt = "" }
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
      let transport: URLSession
      if let cliAccountID {
        let config = hostedSession.configuration
        var headers = config.httpAdditionalHeaders ?? [:]
        headers["X-Autohand-Account-Id"] = cliAccountID
        config.httpAdditionalHeaders = headers
        transport = URLSession(configuration: config)
      } else {
        transport = hostedSession
      }
      backend = AutohandLanguageModel(
        model: model, apiKey: cliToken ?? key, session: transport, requestPolicy: policy)
    }
    return LanguageModelSession(
      model: backend, instructions: "Answer the user’s questions conversationally and concisely.")
  }
}

private struct CLILogin: Decodable {
  struct Auth: Decodable { let token: String? }
  struct Cloud: Decodable { let accountToken: String? }
  struct API: Decodable { let accountId: String? }
  let auth: Auth?
  let autohandai: Cloud?
  let api: API?
}
