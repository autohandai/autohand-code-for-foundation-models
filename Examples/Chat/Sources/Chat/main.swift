import AutohandForFoundationModels
import Foundation
import FoundationModels

guard CommandLine.arguments.count > 2,
  let selected = AutohandModel(rawValue: CommandLine.arguments[1])
else {
  FileHandle.standardError.write(Data("Usage: swift run Chat <fantail|moa> <prompt>\n".utf8))
  exit(2)
}
guard let key = ProcessInfo.processInfo.environment["AUTOHAND_API_KEY"], !key.isEmpty else {
  FileHandle.standardError.write(Data("Set AUTOHAND_API_KEY in your local environment.\n".utf8))
  exit(2)
}
let model = AutohandLanguageModel(model: selected, apiKey: key)
let session = LanguageModelSession(model: model)
let response = try await session.respond(
  to: CommandLine.arguments.dropFirst(2).joined(separator: " "))
print(response.content)
