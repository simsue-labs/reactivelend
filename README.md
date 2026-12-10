# ReactiveLend — a vault that rebalances itself from another chain

**Cross-chain lending automation with Reactive Smart Contracts.** Users deposit once; a reactive
contract on Reactive Network watches the supply rates of two lending pools on Sepolia and asks the
vault to move liquidity when one pool is meaningfully better — without a keeper bot, a cron job, or
an off-chain signer.

Built for the **Reactive Network "Cross-chain Lending Automation" bounty** (DoraHacks, deadline
2026-12-28).

**It runs on live testnets, not just in tests.** On 2026-12-11 a real `RateUpdated` log on Sepolia
made the reactive contract on Reactive Lasna request a callback, and the callback proxy moved the
vault's whole position from Pool B to Pool A. Addresses, transactions and the full trace are in
[DEPLOYMENT.md](DEPLOYMENT.md).

| what | where |
|---|---|
| vault (live) | `0x04B9214Fd35E839e758E88b167DCF04122154115` on Sepolia |
| reactive contract (live) | `0x15816B83ef6F69e5A8d561930F1d7bEBBC44e4CE` on Reactive Lasna |
| rebalance callback tx | [`0xea1c12f8…`](https://sepolia.etherscan.io/tx/0xea1c12f8c987f88c677fc26451886d7ac1f6578706ad9db3741270dc8a54ab62) |
| tests | `forge test` → 33/33 |

## Why this needs a reactive contract

A rebalancing vault normally needs someone to notice the rate change and send a transaction: a
keeper bot with a private key, a cron job paying gas, or an operator. That is an off-chain trust
assumption and a liveness assumption. Here the trigger is a *log on Sepolia*, observed by Reactive
Network, which then calls back into Sepolia. The vault's policy lives on-chain and the executor is
a callback contract, not an EOA.

```
   Sepolia                          Reactive Lasna                    Sepolia
┌──────────────┐   RateUpdated   ┌───────────────────┐  callback    ┌──────────────┐
│ Pool A       │ ──────────────► │ LendingRebalancer │  request     │ VaultCallback│
│ Pool B       │                 │  compares rates   │ ───────────► │      │       │
└──────────────┘                 └───────────────────┘  (proxy)     └──────┼───────┘
       ▲                                                                  │ rebalance()
│                    deposit / withdraw                                 ▼
└──────────────────────────── LendingVault ◄──────────────────────────────┘
```

## Contracts

| contract | chain | job |
|---|---|---|
| `MockLendingPool` | Sepolia | a lending market: `deposit`, `withdraw`, `rateBps`, emits `RateUpdated` |
| `LendingVault` | Sepolia | one deposit for the user, shares, allocation across pools, `rebalance()` restricted to its executor |
| `VaultCallback` | Sepolia | receives the Reactive callback; checks it came from the proxy and from our reactive contract, then calls `vault.rebalance()` |
| `LendingRebalancer` | Lasna | subscribes to both pools' `RateUpdated` logs; decides which pool should hold the liquidity; requests the callback |

The vault holds the policy (`minRateDeltaBps`) and the funds. The reactive contract holds only the
decision. Neither can move user funds without the other, and the callback contract is the only
address allowed to trigger a rebalance.

### Rebalance rule

```
best   = pool with the highest rateBps
delta  = best.rateBps - current.rateBps
move   = best != current && delta >= minRateDeltaBps
```

`LendingRebalancer` only signals when the winner *changes*, so a rate that keeps ticking inside the
same pool does not produce a stream of callbacks. The vault re-checks the rule itself before moving
anything: the reactive contract decides *when to ask*, the vault decides *whether to move*.

### The callback path, in the current Reactive API

The reactive contract uses `SYSTEM.requestCallback(...)` with `CallbackConfiguration_V_1_0` (not the
deprecated `Callback` event), and the payload reserves its first `address` argument:

```solidity
bytes memory payload = abi.encodeWithSignature("onRebalance(address)", address(0));
SYSTEM.requestCallback(
    ISystemContract.CallbackVersion.V_1_0,
    abi.encode(ISystemContract.CallbackConfiguration_V_1_0({
        chainId: originChainId,      // 11155111
        recipient: callbackContract, // VaultCallback on Sepolia
        gasLimit: callbackGasLimit,  // 1,000,000
        payload: payload
    }))
);
```

The callback proxy overwrites that first argument with the reactive contract's address, and
`VaultCallback` checks both halves of the proof: `onlyServiceProvider` (the caller is the proxy) and
`onlyCallbackSender` (the injected address is our rebalancer). It inherits `AbstractCallback`, so the
proxy can bill it for delivery (`pay`/`debt`) — a receiver that cannot pay does not get called.

Because `_CALLBACK_SENDER` is immutable, the deployment order follows Reactive's documented cycle:
deploy the reactive contract → deploy the receiver with its address → `setCallbackContract()` on the
reactive contract (owner only) and `setExecutor()` on the vault.

## Run the tests

```bash
curl -L https://foundry.paradigm.xyz | bash && foundryup
forge test -vv
```

```
Ran 14 tests for test/Rebalancer.t.sol        — 14 passed
Ran 10 tests for test/Vault.t.sol             — 10 passed
Ran  6 tests for test/Callback.t.sol          —  6 passed
Ran  2 tests for test/VaultMultiPool.t.sol    —  2 passed
Ran  1 test  for test/EndToEnd.t.sol          —  1 passed
```

`EndToEnd.t.sol` walks the whole path: a user deposits, both pools report a rate, pool A overtakes,
the reactive contract requests a callback, the test replays that request the way the proxy would
(with the sender address injected into the first argument), and the vault moves the liquidity — then
the user withdraws the full principal.

The rebalancer tests put a recording system contract at `0x8888888888888888888888888888888888888888`
(`test/mocks/MockSystem.sol`), so they check what the reactive contract actually does against the
network API: two subscriptions with the right topic, and a callback request whose chain, recipient,
gas limit and payload are exactly right.

## Deploy

```bash
# 1. Sepolia: two pools + the vault
export PRIVATE_KEY=... SEPOLIA_RPC=...
forge script script/Deploy.s.sol:DeploySepolia --rpc-url $SEPOLIA_RPC --broadcast

# 2. Lasna: the reactive contract (needs lREACT; 1 Sepolia ETH → 100 lREACT through
#    the faucet at 0x9b9BB25f1A81078C544C829c5EB7822d747Cf434 on Sepolia)
export LASNA_RPC=https://lasna-rpc.rnk.dev/ POOL_A=... POOL_B=... VAULT=...
export RSC_VALUE=0.75ether
forge script script/Deploy.s.sol:DeployReactive --rpc-url $LASNA_RPC --broadcast

# 3a. Sepolia: deploy the receiver, make it the vault's executor, fund its callback fees
export CALLBACK_PROXY=0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4 RSC=...
export CALLBACK_FUNDING=0.004ether
forge script script/SetReactive.s.sol:WireSepolia --rpc-url $SEPOLIA_RPC --broadcast

# 3b. Lasna: name the receiver on the reactive contract
export CALLBACK=...
forge script script/SetReactive.s.sol:SetCallback --rpc-url $LASNA_RPC --broadcast
```

`CALLBACK_PROXY` is Reactive's callback proxy on the origin chain. `RSC_VALUE` funds the reactive
contract (it pays for its own reactive transactions in lREACT), `CALLBACK_FUNDING` funds the receiver
(the proxy bills it in ETH for each callback).

## What the deployment taught us (kept as notes, not hidden)

Two things only a real deployment shows, and both are fixed in this repository:

1. **The gas limit is not the gas you get.** A callback request with `gasLimit = 300,000` reached the
   receiver with ~53,000 gas, because the proxy reserves the rest for its accounting and for
   settling the callback fee. The vault call ran out of gas and the proxy emitted
   `CallbackFailure` while still charging the fee. Requests here use `1,000,000`; `setCallbackGasLimit`
   lets the owner raise it without redeploying the reactive contract.
2. **Addressing the vault directly does not work.** The callback has to be addressed to the
   `VaultCallback` contract, which is the vault's executor; a request aimed at the vault itself
   arrives with `msg.sender = proxy` and reverts with `NotExecutor`.

## Honest limits

- **The pools are mocks.** They expose the same surface the vault needs (deposit, withdraw, rate,
  event) but they are not Aave. The point of the bounty is the automation path, and a mock pool makes
  the rate signal deterministic and the demo reproducible. Swapping in Aave v3 is a change of two
  addresses and one adapter.
- **The payout rate is simulated.** Real yield accrues per block; here `rateBps` is an input the demo
  changes. The vault's accounting (`totalAssets`) is independent of it.
- **No upgradeability, no audit.** Testnet only.
- **One trusted constant remains:** the callback proxy address on the origin chain, set at
  construction. It is the network's own contract, and the receiver also pins the reactive contract,
  so a wrong proxy fails closed rather than open.
- `reactive-lib` is vendored (`vendor/reactive-lib`, the official `reactive-lib-omni` sources) so the
  repository builds without submodules.

MIT.
