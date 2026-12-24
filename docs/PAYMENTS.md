# Payments over the mesh

Cashu and Lightning ride as ordinary private chat text, the same way BitChat does. The mesh does not have a separate payment packet for them. A BitChat phone can read the message.

The chat scans each message for:

- a Cashu token (`cashuA…` or `cashuB…`, or a `cashu:` link)
- a Lightning link (`lightning:…`, a BOLT11 invoice, or an LNURL)

A match shows a chip under the bubble. Lightning opens in a wallet app. An incoming Cashu chip saves the proofs into the pocket wallet on this phone. The sender's own Cashu chip does not, because redeeming it would take the payment back.

To put sats on this phone, enter an amount. If this phone already holds notes, new notes come from that same mint. If it does not, the person pastes that mint's link. This phone does not fill one in. That mint returns a Lightning invoice. After that invoice is paid, this phone blinds new notes, the mint signs them, and they become the balance. The mint sees the amount and that this phone asked. The same notes can pay a Lightning invoice. This phone asks the mint already named on those notes for a melt quote, spends notes that cover the invoice plus the mint's fee reserve, and keeps whatever change the mint returns. Every mint request goes through Tor. If Tor is not ready, the request is not sent on the clearnet.

The pocket wallet sends notes that add up to the exact amount. If they do not, and Tor is ready, it swaps some of those notes at that mint for the send amount plus change, then sends. A mint that charges a per-proof fee gets that fee taken out of the notes before the send amount and the change are built.

A received token is saved as pending. When this phone has internet and Tor is ready, it asks that token's mint to swap the notes for fresh ones in the mint's denominations, then deletes the originals. Until the mint accepts, the chip says the payment is on the way and the notes cannot be sent. The token is a compact `cashuB` string with the optional DLEQ data left out. If it fits in 255 bytes it rides as one private message, which BitChat can read. If it is longer, Meshing sends it as several `mshc` parts and the receiving phone joins them into one chip. BitChat drops those parts after decrypt.

A signed payload can still arrive as content type `0x30`. This phone drops those bytes after decrypt. It does not store them, it does not hand them to a wallet, and it does not send a receipt. BitChat drops `0x30` the same way. Cashu and Lightning in ordinary chat text still show a chip.
