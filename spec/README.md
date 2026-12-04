# Model checking a Foundation Models turn

`ModelTurn.tla` models the boundary between an inference stream and the events an executor can hand to Apple's Foundation Models. Text can be visible before the response finishes. An incomplete tool call can trigger a side effect if it reaches the framework. The model therefore distinguishes receiving fragments, seeing a finish reason, receiving the stream terminator, validating a batch, and sending individual events.

## Run TLC

Install Java 17 or newer and run the following commands from the repository root. The pinned checker and generated state files stay in a temporary directory. [TLA+ tools v1.7.4](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4)

```sh
work=$(mktemp -d)
curl --fail --location --output "$work/tla2tools.jar" \
  https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar
echo "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88  $work/tla2tools.jar" | shasum -a 256 -c -
(cd spec && java -Xmx512m -XX:+UseParallelGC -cp "$work/tla2tools.jar" tlc2.TLC \
  -workers 1 -metadir "$work/states" -config ModelTurn.cfg ModelTurn)
```

A successful run ends with `Model checking completed. No error has been found.` The configuration includes both models and normal, guided, and required-application-tool turns. Two abstract slots allow TLC to explore fragmented arguments, a missing lower index, duplicate IDs, an invalid second call, and cancellation between valid calls.

## What the properties check

| Property | Operational meaning |
| --- | --- |
| `DispatchSafety` | Every published application call belongs to a completely validated batch, after a tool finish and successful stream completion. Application tools remain eligible in guided mode. |
| `GuidedSafety` | A structured response comes from exactly one private schema call in guided mode. No application call is published from that batch. |
| `RequiredApplicationTool` | An executor turn with an effective policy of `.required` can only finish successfully by emitting a registered application call. The private schema function cannot satisfy this policy. |
| `NoOutputAfterTerminal` | Once a turn ends, fails or cancels, no further event can appear. Earlier text or a prefix of an already validated tool batch can remain visible. |
| `ModelIsStable` and `TypeOK` | Each turn retains its selected Fantail or Moa identity and stays within the modeled states. |

To inspect a counterexample, copy the module and config to a temporary directory. Remove the `sawDone` guard **only in `Validate`** and rerun TLC. A complete-looking call can now reach the channel without a wire terminator. To exercise batch validation, remove the singleton check **only in the private schema branch of `Validate`**. TLC can then produce two private schema calls that violate `GuidedSafety`.

A slot records whether the accumulated arguments are a complete acceptable object and whether the name and ID are eligible. Byte-level SSE parsing, image encoding, execution of application tools, and Apple's decoding of a `Generable` type belong to the implementation and framework. The model checks safety for one bounded turn. It assumes no deadline for an upstream that stays open indefinitely. [Executor decision](../docs/adr/0001-hosted-model-executor.md) · [Implementation](../Sources/AutohandForFoundationModels/) · [Tests](../Tests/AutohandForFoundationModelsTests/)

## Stream identity, refusals and buffering

Run the same TLC command with `-config StreamEnvelope.cfg StreamEnvelope`. This second model checks the envelope guard before native tool dispatch. Each frame can omit a model, match the requested model, or identify another model. A refusal is sticky until completion. The model bounds accumulated tool data using three abstract units. The implementation measures actual UTF-8 bytes and limits call indices independently. Removing the refusal guard from `Complete` produces a counterexample in which a tool batch is published after a refusal. Text already streamed to a consumer before a later error remains visible.
