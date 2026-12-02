# Payments over the mesh

A phone with no internet cannot get a Bitcoin or Lightning confirmation by itself. Meshing carries a **signed payment** inside the same encrypted private packet the mesh already relays (`noiseEncrypted`, content type `0x30`). Relays never see the payment. BitChat phones still forward the outer packet, because they do not need to understand the inner type. A BitChat app that decrypts an unknown type drops it.

The envelope is a short TLV:

- `0x00` message id
- `0x01` asset name, for example `lightning`
- `0x02` a note the chat can show
- `0x03` the signed payload, at most 255 bytes

The signed payload is produced on the sender's phone before the message is sent. The mesh's job is to move those bytes to a phone that later has internet. That phone submits them. Until a submission succeeds, the chat shows the payment as **on the way**, not as paid.

v1 does not build a wallet, pick a chain, or submit anything. The content type is reserved so a later wallet can call `MeshEngine.sendPayment` without a new Bluetooth packet.
