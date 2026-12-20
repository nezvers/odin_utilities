package freenet

// The contract of a blob (chunk_contract/contract.odin, built with `odin run freenet/tool/chunk -- --write freenet/chunk_contract.contract`):
// every program must put and read the SAME bytes, because the code hash is part of the name of a contract, so it is embedded, not built.
CHUNK_CONTRACT :: #load("chunk_contract.contract")
