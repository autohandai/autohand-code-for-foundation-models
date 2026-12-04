# Autohand for Foundation Models

Use Fantail and Moa in an Apple app through `LanguageModelSession`. The session sends prompts to Autohand, streams the answer into the Foundation Models transcript, and can invoke Swift tools registered by your app. Inference requires a network connection and an Autohand account with access to the selected model.

## Run the example in Xcode

Open the Model Workbench project from the repository, select the **ModelWorkbench** scheme and **My Mac**, then choose **Product → Run**. Leave the connection on **Local fixture** for a reproducible first run. Send the sample prompt with Fantail, then switch to Moa and choose **Structured** to see a typed release summary. For a hosted request, select **Autohand API** and supply your own development key. [Model Workbench project and instructions](Examples/ModelWorkbench/) · [Walkthrough with screenshots](https://docs.autohand.ai/integrations/apple-foundation-models)

## Install

Use Xcode 27 and deploy to macOS 27, iOS 27, visionOS 27, or watchOS 27. Add the package in Xcode using **File → Add Package Dependencies**, or add these entries to your manifest.

```swift
// Package dependencies
.package(url: "https://github.com/autohandai/autohand-code-for-foundation-models.git", from: "0.2.0")

// Target dependencies
.product(name: "AutohandForFoundationModels", package: "autohand-code-for-foundation-models")
```

The package uses the open-source [Autohand Swift SDK](https://github.com/autohandai/code-agent-sdk-swift) for authentication, HTTP transport, server-sent events, and cancellation.

## Start a local session

For a personal development run, select your account in [Console API Keys](https://console.autohand.ai/api-keys). Select **Create API Key**, enter a name such as `swift-local`, and select **Create Key**. Select **Copy key** before closing the dialog. The full value appears once. Store it in a password manager or Keychain, then supply it to your local process through `AUTOHAND_API_KEY`. Inference calls are charged to the account that owns the key. Each conversation sends its instructions, previous prompts and answers, and tool outputs to the endpoint configured for the model.

```swift
import AutohandForFoundationModels
import Foundation
import FoundationModels

func summarize(key: String) async throws -> String {
    let model = AutohandLanguageModel(model: .fantail, apiKey: key)
    let session = LanguageModelSession(model: model, instructions: "Answer in two sentences.")
    return try await session.respond(to: "Explain actor isolation in Swift.").content
}
```

Try the [command-line example](Examples/Chat) on macOS. Set `AUTOHAND_API_KEY` in your shell before running it.

```sh
swift run --package-path Examples/Chat Chat fantail "Explain actor isolation in Swift."
```

Choose `.fantail` for a focused coding question or `.moa` for a larger reasoning task. The model is fixed for the life of the session. Create a new session to change models. See the [Fantail](https://docs.autohand.ai/models/fantail) and [Moa](https://docs.autohand.ai/models/moa) model references.

## Read a streaming answer

Each snapshot contains all text received for the current answer. Assign it directly to a view's displayed text. An interrupted stream can leave a visible partial snapshot and throw before completion.

```swift
for try await snapshot in session.streamResponse(to: "Explain the trade-off in one paragraph.") {
    print(snapshot.content)
}
```

## Decode a typed answer

Foundation Models derives the result schema from your Swift type. The adapter submits the schema as a function definition, waits for a complete call, and returns its arguments to Foundation Models for decoding. Typed results become available after the complete structured payload arrives.

```swift
@Generable
struct Review {
    var summary: String
    var needsFollowUp: Bool
}

let review = try await session.respond(to: "Review the test plan above.", generating: Review.self)
print(review.content.summary)
```

## Give the session an application tool

The app owns tool implementations and their permissions. The adapter sends definitions to the model, validates the completed call batch, and passes it to Foundation Models. The framework invokes registered tools locally and starts a follow-up turn with the results. A tool with side effects should validate its arguments and enforce any approvals your app requires.

```swift
struct BuildNumber: Tool {
    let name = "buildNumber"
    let description = "Read the build number for this application."
    @Generable struct Arguments {}
    func call(arguments: Arguments) async throws -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
    }
}

let toolsSession = LanguageModelSession(model: model, tools: [BuildNumber()])
let answer = try await toolsSession.respond(to: "Which build am I running?")
```

The name `autohand_structured_response` is reserved for schema-guided answers. When tools accompany a result schema, the model may request application tools before it submits the final answer.

## Images and generation options

Pass an image attachment in a user prompt to upload it alongside text. The default PNG encoding preserves the pixel dimensions and alpha channel. Choose JPEG to reduce mobile upload size. The adapter scales the longest side to the configured maximum, preserves the aspect ratio, and composites transparent pixels onto white.

An output-token budget applies on every model request, including tool follow-ups. If a turn requests fewer tokens, that smaller limit wins. The budget caps each request individually. An application can still start multiple requests in a session.

```swift
let policy = AutohandRequestPolicy(
    maximumOutputTokens: 2048,
    imageEncoding: .jpeg(maximumDimension: 1024, quality: 0.8)
)
let limitedModel = AutohandLanguageModel(model: .fantail, apiKey: key, requestPolicy: policy)
```

On OS 27.2 and later, a user prompt may include a Foundation Models data attachment containing UTF-8 plain text. Query `try await model.supportsDataAttachmentType(.utf8PlainText)` before presenting a file picker. The adapter sends the decoded text in the original segment order. It rejects binary files, UTF-16 text, and malformed UTF-8 locally.

`GenerationOptions` supports maximum response tokens, temperature, greedy sampling, top-k, top-p, and tool calling modes. With the required tool mode, a dynamic profile can release the requirement after the application has observed the tool result. Sampling seeds return an error. For Moa, reasoning levels light, moderate, and deep select `medium`, `high`, and `xhigh` respectively. Fantail rejects an explicit reasoning level.

## Ship an app with your own backend

Keep your Autohand API key on your server. Authenticate the user to your backend and supply an asynchronous credential provider for the proxy's HTTPS API root. The executor awaits the closure immediately before every HTTP request. A follow-up after a tool call can therefore use a renewed token. If refreshing fails, the turn fails before it sends the prompt. The SDK appends `chat/completions` to the base URL and sends the supplied token in the Authorization bearer header. The proxy verifies the user, enforces its model and usage policy, substitutes its server-side Autohand key, and forwards the upstream SSE response without buffering.

```swift
func makeProxyModel(
    endpoint: URL,
    currentToken: @escaping @Sendable () async throws -> String
) -> AutohandLanguageModel {
    AutohandLanguageModel(model: .moa, baseURL: endpoint, tokenProvider: currentToken)
}
```

A developer can provide their own key in a local tool. A shared production key embedded in an application bundle can be extracted. Prompts, images, schema descriptions, tool arguments, and tool output traverse the remote inference path. Request only data your users intend to send.

## Restore a conversation with tools

Pass your saved `Transcript` to `LanguageModelSession(model:tools:transcript:)`. Register your current tools for future calls. Each saved call batch needs one result with the same call ID and tool name for every member. Parallel results can arrive in any order. A missing, repeated, or unrelated result raises `AutohandRequestError.invalidToolHistory` before authentication or network access. Persist a completed turn as a unit so a restored conversation can resume cleanly.

## Inspect a completed turn

If the gateway reports token usage, read the native response usage to distinguish cached input from total input and reasoning tokens from total output. A gateway may omit usage details. See [the response contract](docs/adr/0002-app-credentials-request-limits-and-stream-validation.md) for how separately reported reasoning is counted.

```swift
let response = try await session.respond(to: "Summarize our last decision.")
print(response.usage.input.cachedTokenCount, response.usage.output.reasoningTokenCount)
```

A response or tool-call transcript entry can also contain an upstream completion ID under the metadata key `autohand.completionID`. Use it to correlate a turn with server-side diagnostics.

## Failures and cancellation

Cancel the task consuming the session to stop generation. The executor propagates cancellation to the SDK. Rate limiting and network timeout use `LanguageModelError`. An explicit model refusal raises `LanguageModelError.refusal` with the model's explanation. A stream naming a different model raises `AutohandGenerationError.modelMismatch`. Tool requests exceeding 128 pending call slots or 4 MiB of accumulated call data raise `AutohandGenerationError.toolCallLimit` before local tools receive the batch. A truncated response raises `AutohandGenerationError.outputLimit`. Incomplete streams, unexpected tool names, and malformed arguments fail the turn. The adapter does not replay requests automatically. Let the user decide whether to repeat a turn that may already have run a local tool.

## Development

Run `swift test` on macOS 27 with Xcode 27. The tests exercise the Apple session APIs and replace the HTTP transport with local fixtures. Running tests needs no account or key. See the [architecture decision](docs/adr/0001-hosted-model-executor.md), [0.2.0 request and response decisions](docs/adr/0002-app-credentials-request-limits-and-stream-validation.md), and [TLA+ models](spec/README.md) for the lifecycle and the boundaries of its checks.

Licensed under [Apache 2.0](LICENSE).
