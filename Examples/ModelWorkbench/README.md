# Model Workbench

Run Fantail or Moa through a native macOS Foundation Models session. The app shows streaming text and decodes a structured response into the Swift type `ReleaseSummary`. It opens in **Local fixture** mode, so you can run the complete example without a key.

## Run in Xcode

1. Clone the entire repository. The project resolves the package at the repository root using a relative path.
2. On macOS 27 or later, open **ModelWorkbench.xcodeproj** in Xcode 27 with Swift 6.4 or later.
3. Select the **ModelWorkbench** scheme and **My Mac** destination. Choose **Product → Run**.
4. Leave **Local fixture** selected and press **Send**. Switch **Response format** to **Structured** and send again. The release decision, evidence, and next check are decoded fields from the generated Swift type.
5. Select **Moa** to start a new model session. Change **Output token cap** to set a per-model ceiling of 256, 512, or 1,024 tokens. Changing the cap, connection, or model clears the transcript. Changing the response format preserves it.

The token counts and completion ID below a reply come from the Foundation Models response and transcript metadata. Fixture mode supplies example counts. Hosted mode displays the counts and ID the service returned.

The fixed fixture replays a release-signing review for any prompt. A custom `URLProtocol` intercepts its requests inside the process and returns SSE events to the Autohand Swift SDK. The same Foundation Models session and adapter consume those events in the app and in tests.

![Moa returns a structured release review in the local fixture](Screenshots/workbench.png)

## Run against Autohand

Choose **Autohand API** and enter a personal developer key in the secure field. Pick Fantail or Moa, write your prompt, and press **Send**. The SDK sends the current session to `https://api.autohand.ai/v1/chat/completions`. The app keeps the key in memory. Hosted generation requires network access and uses the account associated with that key. Create a key in [Autohand Console](https://console.autohand.ai/api-keys).

This sample is for local development. For a distributed app, use a backend to authorize requests and keep the service key on that backend. The [package guide](../../README.md) describes the token-provider initializer.

## Test

Run **Product → Test** or run the same scheme from a terminal in this directory.

```sh
xcodebuild -project ModelWorkbench.xcodeproj -scheme ModelWorkbench \
  -destination 'platform=macOS' test
```

The tests send fixture responses through real Apple sessions, check that hosted mode requires a key, and inspect the hosted request with a local HTTP interceptor. They use no production credentials.

![Xcode running the ModelWorkbench scheme on My Mac](Screenshots/xcode-run.png)
