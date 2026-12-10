# ReactiveLend — a vault that rebalances itself from another chain

**Cross-chain lending automation with Reactive Smart Contracts.** Users deposit once; a reactive
contract on Reactive Network watches the supply rates of two lending pools on Sepolia and asks the
vault to move liquidity when one pool is meaningfully better — without a keeper bot, a cron job, or
an off-chain signer.

Built for the **Reactive Network "Cross-chain Lending Automation" bounty** (DoraHacks, deadline
2026-12-28).

## Why this needs a reactive contract

A rebalancing vault normally needs someone to notice the rate change and send a transaction: a
keeper bot with a private key, a cron job paying gas, or an operator. That is an off-chain trust
assumption and a liveness assumption. Here the trigger is a *log on Sepolia*, observed by Reactive
Network, which then calls back into Sepolia. The vault's policy lives on-chain and the executor is
a callback contract, not an EOA.

```
   Sepolia                          Reactive Lasna                 Sepolia
┌──────────────┐   RateUpdated   ┌───────────────────┐  Callback  ┌──────────────┐
│ Pool A       │ ──────────────► │ LendingRebalancer │ ─────────► │ VaultCallback│
│ Pool B       │                 │  compares rates   │            │      │       │
└──────────────┘                 └───────────────────┘            └──────┼───────┘
       ▲                                                                  │ rebalance()
       │                    deposit / withdraw                            ▼
       └──────────────────────────── LendingVault ◄───────────────────────┘
```

## Contracts

| contract | chain | job |
|---|---|---|
| `MockLendingPool` | Sepolia | a lending market: `deposit`, `withdraw`, `rateBps`, emits `RateUpdated` |
| `LendingVault` | Sepolia | one deposit for the user, shares, allocation across pools, `rebalance()` restricted to its executor |
| `VaultCallback` | Sepolia | receives the Reactive callback; verifies the proxy and the reactive contract, then calls `vault.rebalance()` |
| `LendingRebalancer` | Lasna | subscribes to both pools' `RateUpdated` logs; decides which pool should hold the liquidity; emits `Callback` |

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
same pool does not produce a stream of callbacks.

## Run the tests

```bash
curl -L https://foundry.paradigm.xyz | bash && foundryup
forge test -vv
```

```
Ran 12 tests for test/Vault.t.sol              — 12 passed
Ran  8 tests for test/Rebalancer.t.sol         —  8 passed
Ran  5 tests for test/Callback.t.sol           —  5 passed
Ran  1 test  for test/EndToEnd.t.sol           —  1 passed
```

`EndToEnd.t.sol` is the one to read: a user deposits, both pools report a rate, pool A
overtakes, the reactive contract emits a `Callback`, the test decodes that callback the way the
proxy would and delivers it to `VaultCallback`, and the vault moves all liquidity to pool A —
then the user withdraws the full principal.

The rebalancer tests call `react()` from the system address with a hand-built `LogRecord`, assert the
`Callback` payload is exactly `rebalance()`, and check that a non-system caller, an unknown pool, a
sub-threshold delta and a repeated winner are all rejected or ignored.

## Deploy

```bash
# 1. Sepolia: pools, vault, callback receiver
export PRIVATE_KEY=... SEPOLIA_RPC=...
forge script script/Deploy.s.sol:DeploySepolia --rpc-url $SEPOLIA_RPC --broadcast

# 2. Lasna: the reactive contract (needs lREACT; 1 Sepolia ETH → 100 lREACT
#    through the faucet at 0x9b9BB25f1A81078C544C829c5EB7822d747Cf434)
export LASNA_RPC=https://lasna-rpc.rnk.dev/ POOL_A=... POOL_B=... VAULT=...
forge script script/Deploy.s.sol:DeployReactive --rpc-url $LASNA_RPC --broadcast

# 3. Point the vault's executor at a callback contract that authorizes the RSC
export RSC=... CALLBACK_PROXY=...
forge script script/SetReactive.s.sol:SetReactive --rpc-url $SEPOLIA_RPC --broadcast
```

## Honest limits

- **The pools are mocks.** They expose the same surface the vault needs (deposit, withdraw, rate,
  event) but they are not Aave. The point of the bounty is the automation path, and a mock pool makes
  the rate signal deterministic and the demo reproducible. Swapping in Aave v3 is a change of two
  addresses and one adapter.
- **The payout rate is simulated.** Real yield accrues per block; here `rateBps` is an input the demo
  changes. The vault's accounting (`totalAssets`) is independent of it.
- **No upgradeability, no audit.** Testnet only.
- `VaultCallback` authorizes both the callback proxy and the reactive contract; with a zero proxy
  address (local runs) every call must come from the zero address, which is impossible — that is
  deliberate, so a half-configured deployment cannot be driven by anyone.

MIT.
