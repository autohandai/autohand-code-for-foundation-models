------------------------------- MODULE ModelTurn -------------------------------
EXTENDS Naturals, FiniteSets

\* Wire indices 0 and 1 are represented by slots 1 and 2.
Slots == {1, 2}
IDs == {"alpha", "beta"}
Names == {"registered", "privateSchema", "unknown"}
Shapes == {"incomplete", "valid"}
Empty == [id |-> "none", name |-> "none", args |-> "incomplete"]
Fragments == [id : IDs \cup {"none"}, name : Names \cup {"none"}, args : Shapes]
Models == {"fantail", "moa"}
\* These are effective policies for a single executor request. A dynamic
\* session policy may change between requests.
Modes == {"normal", "guided", "requireApplication"}

VARIABLES model, mode, phase, calls, reason, sawDone, sent, jsonSent, hasText
vars == <<model, mode, phase, calls, reason, sawDone, sent, jsonSent, hasText>>
Phase == {"streaming", "finished", "toolsReady", "jsonReady",
          "ended", "failed", "cancelled"}
Reasons == {"none", "stop", "tools", "truncated", "invalid"}
Used == {s \in Slots : calls[s] # Empty}
CallIDs == {calls[s].id : s \in Used}

ValidBatch(toolName) ==
    /\ Used \in {{1}, {1, 2}}
    /\ \A s \in Used :
            /\ calls[s].args = "valid"
            /\ calls[s].name = toolName
            /\ calls[s].id \in IDs
    /\ Cardinality(CallIDs) = Cardinality(Used)

Init ==
    /\ model \in Models /\ mode \in Modes
    /\ phase = "streaming" /\ calls = [s \in Slots |-> Empty]
    /\ reason = "none" /\ sawDone = FALSE
    /\ sent = {} /\ jsonSent = FALSE /\ hasText = FALSE

\* Each slot summarizes the accumulated name, ID and argument bytes.
\* Updates over-approximate the possible results of fragment concatenation.
Fragment ==
    /\ phase = "streaming"
    /\ \E s \in Slots, f \in Fragments : calls' = [calls EXCEPT ![s] = f]
    /\ UNCHANGED <<model, mode, phase, reason, sawDone, sent, jsonSent, hasText>>

Text ==
    /\ phase = "streaming" /\ mode # "guided" /\ hasText' = TRUE
    /\ UNCHANGED <<model, mode, phase, calls, reason, sawDone, sent, jsonSent>>

Finish ==
    /\ phase = "streaming" /\ phase' = "finished"
    /\ reason' \in Reasons \ {"none"}
    /\ UNCHANGED <<model, mode, calls, sawDone, sent, jsonSent, hasText>>

WireDone ==
    /\ phase = "finished" /\ sawDone' = TRUE
    /\ UNCHANGED <<model, mode, phase, calls, reason, sent, jsonSent, hasText>>

Validate ==
    /\ phase = "finished" /\ sawDone /\ reason = "tools"
    /\ \/ /\ ValidBatch("registered") /\ phase' = "toolsReady"
       \/ /\ mode = "guided" /\ ValidBatch("privateSchema")
          /\ Cardinality(Used) = 1 /\ phase' = "jsonReady"
    /\ UNCHANGED <<model, mode, calls, reason, sawDone, sent, jsonSent, hasText>>

SendTool ==
    /\ phase = "toolsReady"
    /\ sent' = sent \cup {Cardinality(sent) + 1}
    /\ phase' = IF sent' = Used THEN "ended" ELSE "toolsReady"
    /\ UNCHANGED <<model, mode, calls, reason, sawDone, jsonSent, hasText>>

SendJSON ==
    /\ phase = "jsonReady" /\ phase' = "ended" /\ jsonSent' = TRUE
    /\ UNCHANGED <<model, mode, calls, reason, sawDone, sent, hasText>>

TextEnd ==
    /\ phase = "finished" /\ mode = "normal" /\ reason = "stop"
    /\ Used = {} /\ hasText /\ sawDone /\ phase' = "ended"
    /\ UNCHANGED <<model, mode, calls, reason, sawDone, sent, jsonSent, hasText>>

Terminal == phase \in {"ended", "failed", "cancelled"}
Abort ==
    /\ ~Terminal /\ phase' \in {"failed", "cancelled"}
    /\ UNCHANGED <<model, mode, calls, reason, sawDone, sent, jsonSent, hasText>>
Done == /\ Terminal /\ UNCHANGED vars
Next == Fragment \/ Text \/ Finish \/ WireDone \/ Validate \/ SendTool \/
        SendJSON \/ TextEnd \/ Abort \/ Done
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ model \in Models /\ mode \in Modes /\ phase \in Phase
    /\ calls \in [Slots -> Fragments] /\ reason \in Reasons
    /\ sent \subseteq Slots /\ jsonSent \in BOOLEAN
    /\ sawDone \in BOOLEAN /\ hasText \in BOOLEAN

DispatchSafety ==
    sent # {} => (sawDone /\ reason = "tools" /\ ValidBatch("registered")
                  /\ sent \subseteq Used /\ ~jsonSent)
GuidedSafety ==
    jsonSent => (sawDone /\ reason = "tools" /\ mode = "guided" /\
                 Cardinality(Used) = 1 /\ ValidBatch("privateSchema") /\ sent = {})
RequiredApplicationTool ==
    (mode = "requireApplication" /\ phase = "ended") => (sent # {} /\ ~jsonSent)
NoOutputAfterTerminal ==
    [][Terminal => UNCHANGED <<sent, jsonSent, hasText>>]_vars
ModelIsStable == [][model' = model]_vars
=============================================================================
