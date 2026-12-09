# Payments over the mesh

Payments ride as ordinary private chat text, the same way BitChat does. The mesh does not have a separate payment packet for them. A BitChat phone can read the message.

The chat scans each message for:

- a Cashu token (`cashuA…` or `cashuB…`, or a `cashu:` link)
- a Lightning link (`lightning:…`, a BOLT11 invoice, or an LNURL)

A match shows a chip under the bubble. Lightning opens in a wallet app. An incoming Cashu chip saves the proofs into the pocket wallet on this phone. The sender's own Cashu chip does not, because redeeming it would take the payment back.

The pocket wallet sends an exact set of notes it already holds. It does not ask a mint to make change. The token is a compact `cashuB` string with the optional DLEQ data left out, and it still has to fit in one 255-byte message. Swapping those proofs for fresh ones at the mint, so the sender cannot redeem the same notes, needs the Cashu blind-signature step and is not in this slice.

Content type `0x30` remains reserved and unused. BitChat drops that type after decrypt, so a payment sent that way never becomes a chip.
