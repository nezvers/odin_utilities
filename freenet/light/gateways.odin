#+build !js
package light

// The public gateways of the Freenet network, from https://freenet.org/keys/gateways.toml (read 2026-12-20; the key of each is the hex
// text of the PEM file that list names). Gateways move rarely, but the list is public data that a caller may fetch again and pass in
// `LightOptions.gateways`.

Gateway :: struct {
    address: string,                // "host:port", resolved when a session starts (a gateway may move host with a DNS change)
    key_hex: string,                // 64 hex characters: the static X25519 public key the intro packet is encrypted to
}

GATEWAYS_DEFAULT := [3]Gateway {
    {"gw1.freenet.org:31337", "25836988b1d2449f7971a3c553dc896619a170d9c6ad46e75c2443778d70585a"},
    {"gw2.freenet.org:31338", "a7e93b2b0f6c353a66a115b618547bcb739353f4640f1431cae91833beaf690c"},
    {"gw3.freenet.org:31336", "0d4a65d85b0772d46878668ecbad74332aa599dbea947969eb6c99def5adbb62"},
}
