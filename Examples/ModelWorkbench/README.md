# Model Workbench

Run Fantail or Moa through a native macOS Foundation Models session. The app shows streaming text and decodes a structured response into the Swift type `ReleaseSummary`. It opens in **Autohand API** with a blank message field for a live conversation.

## Run in Xcode

1. Clone the entire repository. The project resolves the package at the repository root using a relative path.
2. On macOS 27 or later, open **ModelWorkbench.xcodeproj** in Xcode 27 with Swift 6.4 or later.
3. Select the **ModelWorkbench** scheme and **My Mac** destination. Choose **Product → Run**.
4. Select **Fantail** or **Moa** and leave **Text** selected. Select **Use CLI sign-in** to use the account already signed in with Autohand Code. Alternatively, paste your Console key into the secure field or launch with `AUTOHAND_API_KEY` in your local Xcode environment. [Get an API key](https://console.autohand.ai/api-keys)
5. Ask “Remember the word kumquat.” Select **Send** or press **⌘Return**. When the reply arrives, ask “Which word did I give you?” The follow-up includes your earlier messages and the model’s replies. Hosted requests use the selected account’s inference quota.
6. **New session** clears the transcript. Changing the key, model, output cap or connection also starts a new session. Changing the response format preserves the conversation.


The token counts and completion ID below a reply come from the Foundation Models response and transcript metadata. Fixture mode supplies example counts. Hosted mode displays the counts and ID the service returned.

For an offline walkthrough, choose **Local fixture** and select **Replay sample**. Switch to **Structured** to see the same release review as a typed decision, evidence, and next check. The demo uses a custom `URLProtocol` to supply fixed responses. Free-form prompts belong in **Autohand API**.

![Moa returns a structured release review in the local fixture](Screenshots/workbench.png)

## Run against Autohand

Choose **Autohand API**. **Use CLI sign-in** reads the account login from the local CLI JSON configuration when clicked and honors the CLI account selection. **Use an API key** disconnects the CLI account. You can also enter a personal developer key in the secure field. Pick Fantail or Moa, write your prompt, and press **Send**. The SDK sends the current session to `https://api.autohand.ai/v1/chat/completions`. The app keeps the key in memory. Hosted generation requires network access and uses the account associated with that key. Create a key in [Autohand Console](https://console.autohand.ai/api-keys).

This sample is for local development. For a distributed app, use a backend to authorize requests and keep the service key on that backend. The [package guide](../../README.md) describes the token-provider initializer.

## Test

Run **Product → Test** or run the same scheme from a terminal in this directory.

```sh
xcodebuild -project ModelWorkbench.xcodeproj -scheme ModelWorkbench \
  -destination 'platform=macOS' test
```

The tests send fixture responses through real Apple sessions, check that hosted mode requires a key, and inspect the hosted request with a local HTTP interceptor. They use no production credentials.

![Xcode running the ModelWorkbench scheme on My Mac](Screenshots/xcode-run.png)
