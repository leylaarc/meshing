# Payments over the mesh

Payments ride as ordinary private chat text, the same way BitChat does. The mesh does not have a separate payment packet for them. A BitChat phone can read the message.

The chat scans each message for:

- a Cashu token (`cashuA…` or `cashuB…`, or a `cashu:` link)
- a Lightning link (`lightning:…`, a BOLT11 invoice, or an LNURL)

A match shows a chip under the bubble. Lightning opens in a wallet app. An incoming Cashu chip saves the proofs into the pocket wallet on this phone. The sender's own Cashu chip does not, because redeeming it would take the payment back.

To put sats on this phone, enter an amount. The mint is Minibits unless you change the address. It returns a Lightning invoice. After that invoice is paid, this phone blinds new notes, the mint signs them, and they become the balance. The mint sees the amount and that this phone asked.

The pocket wallet sends notes that add up to the exact amount. If they do not, and this phone has internet, it swaps some of those notes at the mint for the send amount plus change, then sends. A received token is saved as pending. When this phone has internet, it asks that token's mint to swap the notes for fresh ones in the mint's denominations, then deletes the originals. Until the mint accepts, the chip says the payment is on the way and the notes cannot be sent. The token is a compact `cashuB` string with the optional DLEQ data left out. If it fits in 255 bytes it rides as one private message, which BitChat can read. If it is longer, Meshing sends it as several `mshc` parts and the receiving phone joins them into one chip. BitChat drops those parts after decrypt.

A chat can also carry a signed payload the sender's wallet already produced. That rides inside the encrypted packet as content type `0x30`. The receiving phone keeps the bytes. When this phone has internet and a wallet has set `AppModel.paymentSubmitter`, Meshing hands the bytes over, deletes its copy, and sends a receipt (`0x32`) that contains only the message id. Until then the chat shows the payment as on the way. BitChat drops `0x30` after decrypt, so that phone never shows a chip for it. Cashu and Lightning in ordinary chat text still do.
