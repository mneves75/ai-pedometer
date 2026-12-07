---- MODULE WatchDeliveryOrder ----
EXTENDS Naturals

CONSTANTS ROTATE_BEFORE_ENCODE

VARIABLES
    phoneSender,
    phoneRev,
    phoneClk,
    watchSender,
    watchRev,
    watchGlobalClk,
    retiredSenders,
    wire

vars == <<
    phoneSender, phoneRev, phoneClk,
    watchSender, watchRev, watchGlobalClk,
    retiredSenders, wire
>>

MaxRev == 3

TypeOK ==
    /\ phoneSender \in {1, 2}
    /\ phoneRev \in 1..MaxRev
    /\ phoneClk \in 1..6
    /\ watchSender \in 0..2
    /\ watchRev \in 0..MaxRev
    /\ watchGlobalClk \in 0..6
    /\ retiredSenders \subseteq {1, 2}
    /\ wire \subseteq [sender: {1, 2}, rev: 1..MaxRev, clk: 1..6]

Init ==
    /\ phoneSender = 1
    /\ phoneRev = 1
    /\ phoneClk = 1
    /\ watchSender = 0
    /\ watchRev = 0
    /\ watchGlobalClk = 0
    /\ retiredSenders = {}
    /\ wire = {[sender |-> 1, rev |-> 1, clk |-> 1]}

\* Phone encodes next WatchPayload; at MaxRev it overflows and rotates senderID to 2
SendNext ==
    /\ phoneClk < 6
    /\ LET nextClk == phoneClk + 1 IN
       IF phoneRev < MaxRev THEN
           /\ phoneRev' = phoneRev + 1
           /\ phoneSender' = phoneSender
           /\ phoneClk' = nextClk
           /\ wire' = wire \cup {[sender |-> phoneSender, rev |-> phoneRev + 1, clk |-> nextClk]}
       ELSE IF phoneSender = 1 THEN
           /\ phoneSender' = 2
           /\ phoneRev' = 1
           /\ phoneClk' = nextClk
           /\ LET emittedSender == IF ROTATE_BEFORE_ENCODE THEN 2 ELSE 1 IN
              wire' = wire \cup {[sender |-> emittedSender, rev |-> 1, clk |-> nextClk]}
       ELSE
           UNCHANGED <<phoneSender, phoneRev, phoneClk, wire>>
    /\ UNCHANGED <<watchSender, watchRev, watchGlobalClk, retiredSenders>>

\* Watch accepts any queued message out-of-order according to WatchPayloadAcceptanceState.accept
DeliverMsg(m) ==
    /\ m \in wire
    /\ wire' = wire \ {m}
    /\ IF m.sender = watchSender THEN
           IF m.rev > watchRev THEN
               /\ watchRev' = m.rev
               /\ watchGlobalClk' = IF m.clk > watchGlobalClk THEN m.clk ELSE watchGlobalClk
               /\ UNCHANGED <<watchSender, retiredSenders>>
           ELSE
               UNCHANGED <<watchSender, watchRev, watchGlobalClk, retiredSenders>>
       ELSE IF ~(m.sender \in retiredSenders) THEN
           IF watchSender = 0 \/ m.clk > watchGlobalClk THEN
               /\ retiredSenders' = IF watchSender /= 0 THEN retiredSenders \cup {watchSender} ELSE retiredSenders
               /\ watchSender' = m.sender
               /\ watchRev' = m.rev
               /\ watchGlobalClk' = IF m.clk > watchGlobalClk THEN m.clk ELSE watchGlobalClk
           ELSE
               UNCHANGED <<watchSender, watchRev, watchGlobalClk, retiredSenders>>
       ELSE
           UNCHANGED <<watchSender, watchRev, watchGlobalClk, retiredSenders>>
    /\ UNCHANGED <<phoneSender, phoneRev, phoneClk>>

Next ==
    \/ SendNext
    \/ \E m \in wire : DeliverMsg(m)
    \/ (phoneClk = 6 /\ wire = {} /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

ActiveSenderNotRetired == ~(watchSender \in retiredSenders)

SenderRotationCompletesCleanly ==
    (phoneSender = 2 /\ wire = {} /\ watchGlobalClk >= 2) => (watchSender = 2 /\ watchRev = phoneRev)
====
