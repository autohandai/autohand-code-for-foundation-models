# ADR 0002. Credential lifetime, request limits, and stream validation

Status: Accepted for 0.2.0.

## Context

A mobile app may use one Foundation Models session across several API calls. A tool result can trigger another request after the original proxy credential has expired. Large screenshots consume bandwidth, restored transcripts can contain unfinished tool calls, and an interrupted stream can retain incomplete function arguments. App developers also need to connect a successful turn to an upstream completion and distinguish refusal from transport failure.

## Request construction

`AutohandLanguageModel` accepts an asynchronous, throwing token provider. The executor prepares and validates the current request, checks cancellation, resolves the credential, and passes it to a new value of the SDK client. The underlying URL session is reused. The adapter does not cache a provider-supplied token, refresh after an HTTP rejection, or replay a request. The existing static-key initializer delegates to the same path with a constant provider. The app owns credential storage, issuance, and caching.

`AutohandRequestPolicy` carries limits that follow a model across requests. The output budget becomes `max_tokens` and caps any explicit per-turn value. Both configured limits must be positive. This controls maximum output on an individual inference call. A conversation budget or a spending limit must also account for the number of calls.

The default image encoding preserves the original PNG behavior. The optional JPEG path draws into a bitmap sized to the chosen maximum dimension, preserving aspect ratio and compositing transparency onto white. The request embeds the encoded bytes as an image data URI. On OS 27.2 or later, valid UTF-8 plain-text data attachments become user text. The adapter rejects unsupported data types and invalid text before opening the inference connection.

A single pass over the transcript matches each tool batch with its outputs by call ID and tool name. The pass allows parallel results to arrive in any order and rejects missing, duplicated, or orphaned results. Only outstanding calls occupy the lookup table. An app may reuse a call ID in a later, fully separate batch. Validation does not invoke a tool to repair saved history.

## Response handling

A streamed model identifier, when present, must match the selected Fantail or Moa identifier. An omitted model field remains compatible with gateways that emit compact chunks. On a mismatch, the adapter fails the request before releasing pending tool calls. Incremental text already delivered in earlier snapshots may remain visible to the app.

The reducer accepts up to 128 pending call slots and 4 MiB of aggregate call identifiers, names, and argument bytes in one turn. Exceeding either bound fails the entire batch before dispatch. A streamed refusal becomes a typed Apple `LanguageModelError.refusal` after the SDK finishes the stream, preserving up to 64 KiB of explanation. A refusal cannot dispatch pending application tools.

The first bounded, printable completion ID is recorded in transcript entry metadata under `autohand.completionID`. When usage is available, cached input tokens and reasoning output tokens populate Apple's usage fields. The reducer validates nonnegative counts and uses the upstream total to decide whether reasoning tokens were reported separately. Missing optional usage or completion IDs do not prevent an otherwise valid answer. Callers should use the provider's billing records for charges.

## Alternatives and consequences

A model instance holding a single developer key is convenient for a local command. Distributed apps can now use expiring server-issued tokens with the same session API. Automatic retries would risk repeating billable inference or a follow-up after an application side effect. Retry remains an application decision.

Call limits, JPEG quality, and remote token counts are explicit. A small JPEG may lose text or transparency detail, so PNG remains the default. Pruning unpaired tool messages silently would change the conversation the app restored, so an invalid transcript fails locally.

## Verification

[ModelTurn](../../spec/ModelTurn.tla) models completion, cancellation, and validated tool dispatch. [StreamEnvelope](../../spec/StreamEnvelope.tla) models model mismatches, refusals, and bounded pending tool data before dispatch. These finite models abstract away network bytes, images, credential issuance, and the Apple runtime.

[Request policy tests](../../Tests/AutohandForFoundationModelsTests/RequestPolicyTests.swift) exercise refreshed credentials through a native session, token budgets, image dimensions, text attachments, and transcript replay. [Response tests](../../Tests/AutohandForFoundationModelsTests/OutputFeatureTests.swift) exercise stream behavior against application-visible results and checked metadata.


### Terminal usage receipts

Hosted Fantail can finish a choice and then repeat its index and finish reason in usage receipts. The first receipt can contain provisional counts. Keep the last receipt through the SDK’s end-of-stream check and validate its totals before reporting usage to Apple. A repeated terminal choice must carry usage and have an empty delta for content, refusal, and tool calls. A changed finish reason or additional output still fails the turn.
