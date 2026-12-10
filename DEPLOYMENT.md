# ReactiveLend — live testnet deployment (2026-12-11)

Everything below was executed and verified on chain, not simulated. Network time: KST.

## Deployer

`0x02b9fa57B1AEA04038211c7Ea9477cBAB48FE9f4` (key in `work/keys/reactive_deployer.json` in the
workspace, not in this repository). Funded from the Google Cloud Web3 Sepolia faucet:
tx `0x8ada50782f4d62d4808b2a5cd955e2bb6fb4521ef4957d6bd3e05bb9b7253b6d` (0.05 SepETH), plus
`0x5edc4162e7000aa9aee0c04c1c61c30038589cd3ca33ccc0947ed427dfab3de2` (0.02 SepETH into the
Reactive faucet, for lREACT).

lREACT (Lasna gas) was obtained from Reactive's own faucet by sending Sepolia ETH to
`0x9b9BB25f1A81078C544C829c5EB7822d747Cf434` at the documented 1 ETH → 100 lREACT rate:
tx `0x5d2585ff602021eeda54af852db282631d67292875933782a55b76211b8818d4` (0.01 ETH) and
`0x5edc4162e7000aa9aee0c04c1c61c30038589cd3ca33ccc0947ed427dfab3de2` (0.02 ETH).

## Deployed addresses

| contract | chain | address | tx |
|---|---|---|---|
| MockLendingPool A (320 bps) | Sepolia (11155111) | `0x257E028718Ee153f3b0bedf90Da3E012E8a2B1F0` | `0x7f5be2399996c7fed0286324ce8ccf4d8db13a5f65deba630887a5ed3751ac77` |
| MockLendingPool B (480 bps) | Sepolia | `0x7A7Ee29fea4A6Fb4E99d1188983dd5941b59F8a5` | `0x023de73a69fcf457cbba13fc37af82514a85f49f54328ada47bdee85cd1b7b4b` |
| LendingVault (minRateDelta 100 bps) | Sepolia | `0x04B9214Fd35E839e758E88b167DCF04122154115` | `0xe74c7815fc79ce4054ed7ae04a0588305654a84aef5e3bde55f5fb17efa3fe20` |
| VaultCallback | Sepolia | `0x158c746F9f250aae17CA6f439a574Be52503dD34` | `0xa56cc8a0cc538bf11fe1768edfff7257cb65a8531c43112efbbdcad1a3d0fc55` |
| LendingRebalancer (RSC) | Reactive Lasna (5318007) | `0x15816B83ef6F69e5A8d561930F1d7bEBBC44e4CE` | `0x3fee4eb2be58221a46a2c6f6dc1247736a0d0c29f2919c0b1f87cb51ccb34bb2` |

Wiring:

- `vault.setExecutor(0x158c746F…)` — tx `0x16f9bb3d0f84c81b1907590c82d991cc0df2f948c11e1d94b652789408cdcb05`
- callback funded with 0.004 SepETH for proxy fees — tx `0xb9d8e9b84f5198b31c6b670afb21e8eef09580d970188646c2e99d957ba1c9be`
- `rsc.setCallbackContract(0x158c746F…)` — tx `0xe0336f5d5b6c5602bbfe7e339b4633289d6c302657614ee3c2518b6224842395`

The reactive contract is funded with 0.75 lREACT (constructor value) so it pays for its own reactive
transactions; the callback receiver pays the proxy in ETH (0.004 ETH deposited, ~0.0001 ETH per
delivery).

## The live rebalance, step by step

| # | action | chain | tx / result |
|---|---|---|---|
| 1 | Pool A reports its rate (320 bps) | Sepolia | `0x4b245622405d138a946434f7bb639865ac2b1372a79bb5aa5593de75a5f53254` |
| 2 | Pool B reports its rate (480 bps) → the RSC now has both rates and asks for a callback | Sepolia | `0x4898d6a7682285c5603b7002bca18fbe80c9b045ff03da113c81dcc17030ea0c` |
| 2a | callback delivered to `VaultCallback` (vault empty, nothing to move) | Sepolia | `0xfbfd9f185fc68d2d01333f9a9fea9548f60232b3e57e5a5fa4512223b2755261` |
| 3 | user deposits 0.004 ETH; the vault allocates to the best pool (B, 480 bps) | Sepolia | `0xd00050d3ff9c9cbdbd53042cd71ef5de1e62e37dc25f85dedcf7a4addf6a9151` |
| 4 | Pool A raises its rate to 600 bps — this is the log that matters | Sepolia | `0x601c86c06026f8f59e8d96957e168ccea426d285ff41655d0573f289e2c00943` |
| 5 | RSC on Lasna observes A = 600 > B = 480, requests the callback | Lasna | `rsc.callbacks()` → 2, `rsc.rateA()` → 600 |
| 6 | callback proxy delivers it; `VaultCallback` calls `vault.rebalance()`; **all liquidity moves B → A** | Sepolia | `0xea1c12f8c987f88c677fc26451886d7ac1f6578706ad9db3741270dc8a54ab62` |

Post-conditions (read on chain after step 6):

```
rsc.rateA()            = 600
rsc.rateB()            = 480
rsc.callbacks()        = 2
vault.lastPool()       = 0x257E028718Ee153f3b0bedf90Da3E012E8a2B1F0   (Pool A)
vault.rebalanceCount() = 1
Pool A balanceOf(vault)= 0.004 ETH
Pool B balanceOf(vault)= 0
callback.handled()     = 2
```

Decoded `Rebalanced` event in tx `0xea1c12f8…` (vault `0x04B9214F…`, block 12310069):

```
from  = 0x7A7Ee29fea4A6Fb4E99d1188983dd5941b59F8a5   (Pool B)
to    = 0x257E028718Ee153f3b0bedf90Da3E012E8a2B1F0   (Pool A)
amount= 0.004 ETH
delta = 120 bps
```

## What failed first, and why (kept for the record)

- **First deployment attempt at `gasLimit = 300,000`**: the proxy delivered the call but emitted
  `CallbackFailure` (`tx 0x8bb5ca3c906084b146771d24dfc12ac446da799a61eaf4451cd01ed4b1a341cc`,
  against the earlier callback `0x3B6Bb29c…`). `cast run --trace-depth 20` showed
  `vault.rebalance() → [OutOfGas]` with only ~53k gas forwarded out of the requested 300k: the proxy
  reserves the rest for its own accounting and for settling the fee, which it charged anyway
  (~0.0001 ETH). Fixed by requesting `1,000,000` gas (and by a setter so it can be tuned).
- **The first version of the project addressed the callback to the vault**, not to a receiver
  contract. The proxy calls the destination directly, so the vault saw `msg.sender = proxy` and
  reverted with `NotExecutor`. Fixed by addressing `VaultCallback` and letting it be the only
  executor.
- The initial code was built on the legacy `reactive-lib` (system contract `0x…fffFfF`,
  `authorizedSenderOnly`, `Callback` event). The current network API is `reactive-lib-omni`
  (system contract `0x8888…`, `onlySystem`, `SYSTEM.requestCallback`), and the repository now
  vendors and uses that.

## Reproduce

See the "Deploy" section of [README.md](README.md). The scripts are idempotent per chain: step 1 and
2 deploy a fresh set, step 3 wires them together.
