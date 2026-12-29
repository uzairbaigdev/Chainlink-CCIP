# Chainlink CCIP · Cross-Chain Messenger

A clean, dependency-free **Foundry + Solidity** project that sends and
receives text messages across blockchains using
[Chainlink CCIP](https://docs.chain.link/ccip) (Cross-Chain Interoperability
Protocol).

> **Saylani Bootcamp — Assignment #20 · Chain Link CCIP** (assigned 12/10/2026)
> Author: [Uzair Baig](https://github.com/uzairbaigdev)

## What is Chainlink CCIP?

Blockchains can't talk to each other natively. **Chainlink CCIP** is a
cross-chain messaging protocol secured by Chainlink's decentralized oracle
networks: a contract on the source chain hands a message to its chain's CCIP
**Router**, Chainlink's network verifies and transports it, and the Router on
the destination chain delivers it to the receiver contract. The same rails can
move tokens, but this project focuses on **arbitrary data (text messages)**.

Each chain in CCIP is identified by a **chain selector** (a `uint64` assigned
by Chainlink — not the EVM chain id), and each chain has its own **Router**
contract address.

## How it works

One `CCIPMessenger` is deployed on each chain. The same contract can both
send and receive:

```text
Chain A (source)                                   Chain B (destination)
----------------                                   ---------------------
Alice
  |  sendMessage{value: fee}(selectorB, messengerB, "Hello!")
  v
CCIPMessenger A --ccipSend--> CCIP Router A
                                   |
                          Chainlink oracle network
                          (verify + transport)
                                   |
                              CCIP Router B --ccipReceive--> CCIPMessenger B
                                                              stores message,
                                                              emits MessageReceived
```

1. **Send:** `sendMessage` checks the destination chain is allowlisted and
   supported by the Router, quotes the fee with `getFee`, forwards exactly
   the fee to `router.ccipSend`, and **refunds any excess ETH** to the caller.
2. **Transport:** Chainlink's network picks up the message on chain A and
   delivers it on chain B. This takes minutes on real networks, not seconds.
3. **Receive:** chain B's Router calls `ccipReceive`. The messenger verifies
   the caller really is the Router, the source chain is allowlisted, and the
   sender contract is allowlisted — then stores the message in
   `lastReceivedMessage` (with `lastMessageId`, `lastSourceChainSelector`,
   and `lastSender`) and emits `MessageReceived`.

## Features

- ✅ Send text messages to any allowlisted destination chain
- ✅ Receive messages with source-chain + sender allowlists
- ✅ Fees paid in the native token (ETH), excess automatically refunded
- ✅ `getFee` quote helper before sending
- ✅ Forged-message protection: only the real Router may call `ccipReceive`
- ✅ Owner-managed allowlists and fee-balance withdrawal
- ✅ Local CCIP interface declarations matching the real Router ABI —
  **zero external dependencies**, no vendored Chainlink contracts
- ✅ `MockCCIPRouter` for full local testing, including simulated delivery
- ✅ 17 Foundry tests: happy paths, refunds, every revert path, end-to-end

## Project structure

```text
Chainlink-CCIP/
├── src/
│   ├── CCIPMessenger.sol         # Send + receive cross-chain messages
│   ├── interfaces/
│   │   └── ICCIP.sol             # Local CCIP structs + Router/receiver interfaces
│   └── mocks/
│       └── MockCCIPRouter.sol    # TEST-ONLY Router simulation
├── test/
│   └── CCIPMessenger.t.sol       # 17 Foundry tests
├── script/
│   └── DeployCCIPMessenger.s.sol # Deployment script (env-configured)
├── foundry.toml
└── README.md
```

## Security notes

- **Allowlists are the security model.** Following Chainlink's recommended
  pattern, nothing is trusted by default: the owner must explicitly allowlist
  destination chains (sending), source chains, and sender contracts
  (receiving). A message from an unknown chain or sender reverts.
- **Only the Router may deliver.** `ccipReceive` checks
  `msg.sender == router`, so an attacker can't call it directly and fake a
  cross-chain message.
- **Fees:** the caller attaches ETH for the CCIP fee; only the quoted fee is
  forwarded and the rest is refunded in the same transaction. Keep the
  contract funded only with what you intend to spend, and use `withdraw()`
  (owner-only) to recover leftover balance.
- **The mock is not production code.** `MockCCIPRouter` exists only so tests
  can simulate delivery locally. Never deploy it to a real network.
- ⚠️ This is an educational implementation for a bootcamp assignment. It has
  not been audited — do not use it to custody real funds.

## Quick start

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)

### Build and test

```bash
git clone https://github.com/uzairbaigdev/Chainlink-CCIP.git
cd Chainlink-CCIP
forge build
forge test -vvv
```

Expected result: **17 tests passed, 0 failed.** The tests run entirely
locally against `MockCCIPRouter` — no testnet funds or RPC needed.

## Deploying on real testnets

CCIP Router addresses and chain selectors are **different on every chain**,
and lanes (source → destination pairs) must be supported by Chainlink. Always
look up the current values in the Chainlink CCIP documentation under
**"Supported Networks"** — do not copy addresses from tutorials, as testnet
deployments change. A common practice lane is **Ethereum Sepolia →
Avalanche Fuji**.

You deploy the messenger **once per chain**, then wire up the allowlists:

```bash
# 1. Deploy on the source chain, allowlisting the destination chain
ROUTER_ADDRESS=<source chain Router from Chainlink docs> \
DESTINATION_CHAIN_SELECTOR=<destination chain selector from Chainlink docs> \
forge script script/DeployCCIPMessenger.s.sol:DeployCCIPMessenger \
  --rpc-url <source chain RPC URL> \
  --private-key $PRIVATE_KEY \
  --broadcast

# 2. Deploy on the destination chain, allowlisting the source chain
#    and the source messenger you just deployed
ROUTER_ADDRESS=<destination chain Router from Chainlink docs> \
SOURCE_CHAIN_SELECTOR=<source chain selector from Chainlink docs> \
ALLOWLISTED_SENDER=<CCIPMessenger address from step 1> \
forge script script/DeployCCIPMessenger.s.sol:DeployCCIPMessenger \
  --rpc-url <destination chain RPC URL> \
  --private-key $PRIVATE_KEY \
  --broadcast
```

Then send a message from the source chain (quote the fee first with
`getFee`, and attach at least that much ETH):

```bash
cast send <messenger on source chain> \
  "sendMessage(uint64,address,string)" \
  <destination chain selector> <messenger on destination chain> "Hello CCIP!" \
  --value <fee in wei> \
  --rpc-url <source chain RPC URL> \
  --private-key $PRIVATE_KEY
```

After a few minutes, read `lastReceivedMessage()` on the destination
messenger to see your message arrive. You can also track the message on the
[CCIP Explorer](https://ccip.chain.link) using the `messageId` from the
`MessageSent` event.

> Testnet ETH for fees comes from each network's faucet. The destination
> chain's delivery gas is covered by the CCIP fee, so the receiver contract
> itself does not need funding.

## Tech stack

- **Solidity** 0.8.26
- **Foundry** (Forge build/test, deploy scripts)
- **Chainlink CCIP** (cross-chain messaging via the Router)

## License

[MIT](./LICENSE)
