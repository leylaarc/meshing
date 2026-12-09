# Payments over the mesh

Payments ride as ordinary private chat text, the same way BitChat does. The mesh does not have a separate payment packet for them. A BitChat phone can read the message.

The chat scans each message for:

- a Cashu token (`cashuA…` or `cashuB…`, or a `cashu:` link)
- a Lightning link (`lightning:…`, a BOLT11 invoice, or an LNURL)

A match shows a chip under the bubble. Lightning opens in a wallet app. An incoming Cashu chip opens a `cashu:` wallet. The sender's own Cashu chip does not, because redeeming it would take the payment back.

A token is one message. Private text holds 255 UTF-8 bytes, and splitting a token across messages would destroy it. If a token does not fit, the send stays disabled.

The pocket wallet that mints a token and claims one offline is not in this slice. Content type `0x30` remains reserved and unused. BitChat drops that type after decrypt, so a payment sent that way never becomes a chip.
