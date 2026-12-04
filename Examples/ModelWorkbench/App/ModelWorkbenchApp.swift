import AutohandForFoundationModels
import SwiftUI

@main
struct ModelWorkbenchApp: App {
  var body: some Scene {
    Window("Model Workbench", id: "workbench") {
      WorkbenchView()
    }
    .defaultSize(width: 980, height: 660)
    .windowResizability(.contentMinSize)
  }
}

struct WorkbenchView: View {
  @State private var workbench = Workbench(
    key: ProcessInfo.processInfo.environment["AUTOHAND_API_KEY"] ?? "")
  @State private var activeTask: Task<Void, Never>?

  var body: some View {
    HStack(spacing: 0) {
      controls.frame(width: 235)
      Divider()
      VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 6) {
          Text(workbench.connection == .hosted ? "Conversation" : "Sample transcript").font(
            .system(size: 31, weight: .semibold))
          Text(
            workbench.connection == .fixture
              ? "Local fixture · No network requests" : "Hosted session · api.autohand.ai"
          )
          .font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 30).padding(
          .vertical, 20)
        Divider()
        transcript
        Divider()
        composer
      }
    }
    .frame(minWidth: 800, minHeight: 545)
    .onDisappear { activeTask?.cancel() }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 22) {
      Label("Model Workbench", systemImage: "waveform.path.ecg.rectangle")
        .font(.headline).labelStyle(.titleAndIcon)
      VStack(alignment: .leading, spacing: 8) {
        Text("Connection").font(.headline)
        Picker("Connection", selection: $workbench.connection) {
          ForEach(Connection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
        Text(
          workbench.connection == .fixture
            ? "Replays a release review through the SDK using fixed responses."
            : "Sends prompts and session history to the Autohand API."
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if workbench.connection == .hosted {
          if workbench.usingCLILogin {
            Label("Using CLI sign-in", systemImage: "person.crop.circle")
            Button("Use an API key") { workbench.disconnectCLI() }
          } else {
            SecureField("Autohand API key", text: $workbench.key).textFieldStyle(.roundedBorder)
            Link(
              "Get a Console key", destination: URL(string: "https://console.autohand.ai/api-keys")!
            )
            Button("Use CLI sign-in") { workbench.useCLILogin() }
          }
        }
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("Model").font(.headline)
        Picker("Model", selection: $workbench.model) {
          ForEach(AutohandModel.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("Response format").font(.headline)
        Picker("Response format", selection: $workbench.format) {
          ForEach(OutputFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
        Text(
          workbench.format == .structured
            ? "Decodes a typed ReleaseSummary with three fields."
            : "Streams text snapshots as the response arrives."
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Picker("Output token cap", selection: $workbench.outputCap) {
        ForEach([256, 512, 1024], id: \.self) { Text(String($0)).tag($0) }
      }.pickerStyle(.menu)
      Spacer()
      Button("New session", systemImage: "square.and.pencil") { workbench.reset() }
        .disabled(workbench.entries.isEmpty)
    }
    .padding(20).frame(maxHeight: .infinity).background(.quaternary.opacity(0.35))
    .disabled(workbench.isWorking)
  }

  @ViewBuilder private var transcript: some View {
    if workbench.entries.isEmpty {
      ContentUnavailableView(
        workbench.connection == .hosted ? "Start a conversation" : "Replay a release review",
        systemImage: "text.bubble",
        description: Text(
          workbench.connection == .fixture
            ? "The local demo plays a fixed example."
            : (workbench.hasCredential
              ? "Write a message to start chatting."
              : "Enter a Console key or use your Autohand CLI sign-in."))
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            ForEach(workbench.entries) { item in
              ExchangeView(exchange: item).id(item.id)
            }
          }.padding(.horizontal, 30).padding(.vertical, 24).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: workbench.entries.last?.id) { _, id in
          if let id { proxy.scrollTo(id, anchor: .top) }
        }
      }
    }
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let problem = workbench.problem {
        Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
      }
      if workbench.connection == .hosted {
        TextField(
          "Message " + workbench.model.rawValue.capitalized, text: $workbench.prompt,
          axis: .vertical
        )
        .lineLimit(2...4).textFieldStyle(.plain).font(.body).disabled(workbench.isWorking)
        .padding(12).background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))
      } else {
        Text(Workbench.sample).foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        if workbench.isWorking {
          ProgressView().controlSize(.small)
          Button("Stop") { activeTask?.cancel() }
        } else {
          Button(
            workbench.connection == .fixture ? "Replay sample" : "Send",
            systemImage: "arrow.up.circle.fill"
          ) {
            activeTask = Task { await workbench.generate() }
          }
          .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
          .disabled(!workbench.canSend)
        }
      }
    }.padding(.horizontal, 24).padding(.vertical, 16)
  }
}

private struct ExchangeView: View {
  let exchange: Exchange
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 5) {
        Text("You").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Text(exchange.prompt).font(.body)
      }
      Divider()
      Label(exchange.model.rawValue.capitalized, systemImage: "waveform")
        .font(.headline).foregroundStyle(.indigo)
      if let summary = exchange.summary {
        VStack(alignment: .leading, spacing: 12) {
          Text(summary.decision).font(.title2.weight(.semibold))
          LabeledContent("Evidence", value: summary.evidence)
          LabeledContent("Next check", value: summary.nextCheck)
        }.frame(maxWidth: .infinity, alignment: .leading)
          .padding(14).background(.indigo.opacity(0.07), in: .rect(cornerRadius: 8))
      } else if !exchange.answer.isEmpty {
        Text(exchange.answer).lineSpacing(3)
      }
      if let receipt = exchange.receipt {
        VStack(alignment: .leading, spacing: 3) {
          if receipt.inputTokens > 0 || receipt.outputTokens > 0 {
            Text(
              "\(receipt.inputTokens) input · \(receipt.cachedTokens) cached · \(receipt.outputTokens) output tokens"
            )
          }
          if let id = receipt.completionID { Text(id).fontDesign(.monospaced) }
        }.font(.caption).foregroundStyle(.secondary)
      }
    }.textSelection(.enabled)
  }
}
