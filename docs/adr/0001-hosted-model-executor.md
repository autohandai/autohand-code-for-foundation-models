# ADR 0001 · A Foundation Models executor for hosted Autohand models

**Status** Accepted

## Decision

Expose Fantail and Moa through a Swift enum and Apple's `LanguageModel` protocol. A caller selects a model when constructing `AutohandLanguageModel`; that choice applies to each inference request made through that model instance. Each `LanguageModelSession` owns its transcript and runs its registered Swift tools. The adapter translates one executor request at a time. The Autohand inference SDK owns authentication, HTTP transport and server-sent event framing.

Request history comes from the framework transcript. Translate assistant tool calls and their result IDs on subsequent turns so the server can associate a result with the call that produced it. Keeping a second conversation log inside the executor would risk replaying an old turn or leaking state across sessions. The app decides when to use a hosted Autohand session. Running one requires network access and sends its request content to the configured endpoint.

## Streaming and tool execution

Forward ordinary text deltas as they arrive. A partial result can already be visible when the network fails or the service reports a token limit. Keep tool fragments private until the wire stream has ended successfully and the final reason permits tool calls. At that point, reassemble in index order and validate the **entire** batch. Require contiguous indices, unique nonempty IDs, a registered name, and JSON object arguments. A bad second call must never expose a good first call to the framework.

After validation, send each call to the Foundation Models channel in order. The framework decides how to run it and requests another executor turn if needed. Cancellation can occur after a valid event has been handed to the channel. An event already delivered cannot be withdrawn. Applications should design tools that cause external side effects with that boundary in mind.

## Guided responses

Represent the requested generation schema as the input to a private function named `autohand_structured_response`. Reserve that name in tool registration. An executor request with an effective tool policy of `.required` must call a registered application tool. Suppress the private function on that turn, even when the session requests structured output. If a later turn permits a final answer, the executor can then offer the private function. When guided output and optional application tools are both eligible, allow a batch of registered application calls or exactly one private schema call. Reject a response mixing those two forms. The private call produces response content for Foundation Models to decode. It never becomes an application tool invocation.

The adapter can validate call framing, IDs, names and JSON shape. Apple's generation and tool types remain responsible for interpreting the generated fields. A complete JSON object alone does not establish that it satisfies an application's Swift type.

## Alternatives considered

* A separate session API would require app developers to maintain a second history and tool-dispatch path.
* Emitting tool arguments as each delta arrives would hand the framework a call that might later prove truncated, unknown, or part of an invalid batch.
* Adopting a vendor SDK inside the adapter would duplicate transport and cancellation work already provided by Autohand's Swift SDK.

## Verification

The finite-state model checks publication boundaries in one executor turn, including a cancellation between two validated sends. Tests exercise real Foundation Models sessions against an HTTP fixture. [Model and verification instructions](../../spec/README.md) · [Session and edge-case tests](../../Tests/AutohandForFoundationModelsTests/)
