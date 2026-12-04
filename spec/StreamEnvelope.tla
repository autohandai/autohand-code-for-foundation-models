-------------------------- MODULE StreamEnvelope ---------------------------
EXTENDS Naturals

\* A single executor turn. Gateway envelopes can omit the model, report the
\* requested one, or report another. A refusal suppresses dispatch. An exhausted tool buffer
\* terminates the turn before any pending tool call may cross the channel.
VARIABLES phase, consumed, refused, dispatched, badEnvelope, sawTool
vars == <<phase, consumed, refused, dispatched, badEnvelope, sawTool>>
CONSTANT Limit

Init ==
    /\ phase = "receiving" /\ consumed = 0 /\ refused = FALSE
    /\ dispatched = FALSE /\ badEnvelope = FALSE /\ sawTool = FALSE

Receive ==
    /\ phase = "receiving"
    /\ \E model \in {"omitted", "matched", "other"},
           refusal \in BOOLEAN, n \in 0..(Limit+1):
        LET invalid == model = "other" \/ consumed+n > Limit
        IN /\ phase' = IF invalid THEN "failed" ELSE phase
           /\ refused' = (refused \/ refusal)
           /\ badEnvelope' = (model = "other" \/ consumed+n > Limit)
           /\ consumed' = IF invalid THEN consumed ELSE consumed+n
           /\ sawTool' = (sawTool \/ (~invalid /\ n > 0))
    /\ UNCHANGED dispatched

\* Represents a complete, otherwise valid tool batch (modeled in ModelTurn).
Complete ==
    /\ phase = "receiving" /\ sawTool /\ ~refused
    /\ phase' = "finished" /\ dispatched' = TRUE
    /\ UNCHANGED <<consumed, refused, badEnvelope, sawTool>>
RefusalEnd ==
    /\ phase = "receiving" /\ refused /\ phase' = "failed"
    /\ UNCHANGED <<consumed, refused, dispatched, badEnvelope, sawTool>>
Cancel ==
    /\ phase = "receiving" /\ phase' = "cancelled"
    /\ UNCHANGED <<consumed, refused, dispatched, badEnvelope, sawTool>>
Done == /\ phase # "receiving" /\ UNCHANGED vars
Next == Receive \/ Complete \/ RefusalEnd \/ Cancel \/ Done
Spec == Init /\ [][Next]_vars
MemoryBound == consumed <= Limit
RejectBeforeDispatch == /\ badEnvelope => (phase = "failed" /\ ~dispatched)
                        /\ refused => ~dispatched
=============================================================================
