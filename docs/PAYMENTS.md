# Payments over the mesh

A phone with no internet cannot get a Bitcoin or Lightning confirmation by itself. Meshing carries a **signed payment** inside the same encrypted private packet the mesh already relays (`noiseEncrypted`, content type `0x30`). Relays never see the payment. BitChat phones still forward the outer packet, because they do not need to understand the inner type. A BitChat app that decrypts an unknown type drops it.

The envelope is a short TLV:

- `0x00` message id
- `0x01` asset name, for example `lightning`
- `0x02` a note the chat can show
- `0x03` the signed payload, at most 255 bytes

The signed payload is produced on the sender's phone before the message is sent. The mesh's job is to move those bytes to the recipient. Relays never decrypt them.

The recipient keeps the payload with the chat. `PaymentHandoff.attempt` runs only while that phone has internet, and only if a wallet has set `AppModel.paymentSubmitter`. The wallet returns true after it has taken the bytes. Meshing then deletes its copy. Until that happens, the chat shows the payment as **on the way**, not as paid.

Nothing here builds a wallet, picks a chain, or contacts a payment service. In a chat, you paste a payload the wallet already signed. `BluetoothMesh.sendPayment` carries it. The same wallet sets `paymentSubmitter` to take payloads this phone has received.

When that wallet accepts a payload, this phone sends a receipt (content type `0x31`) whose body is only the message id. The sender's chat then shows that the other phone handed it to a wallet. The receipt does not say the payment was paid.
