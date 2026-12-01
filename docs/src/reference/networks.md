# Deployments

This page is the **canonical registry of official Bazaar deployments**. If an address is not listed here (or reachable from `BazaarFactory.getAllPairs()` on a factory listed here), it is not part of the official deployment — anyone can deploy an AGPL fork, so always verify addresses against this page.

## Arbitrum One (42161) — production target

**Not yet deployed.** Addresses will be published here at launch; until then the only official deployment is the [Arbitrum Sepolia testnet](#arbitrum-sepolia-421614--testnet).

| Contract | Address |
|---|---|
| `BazaarFactory` | *TBD* |
| `BazaarPairTerminator` | *TBD* |
| `BazaarOracle` | *TBD* |
| `BazaarPairLens` | *TBD* |
| `BazaarPair` implementation | *TBD* |

Individual markets are discoverable on-chain from the factory (`getAllPairs()` / `getPairAddress(pairId)`) — the factory is the root of trust for what counts as a real Bazaar pair.

The twelve external libraries these contracts link — eleven by the `BazaarPair` implementation, `ClaimTextLib` by the factory and the terminator — are recorded in `deployments/42161/libraries.args` by deploy step 1 (see [Self-Deployment](../guide/deployment.md)); the record is regenerated whenever the library set changes.

External dependencies on Arbitrum One:

| Contract | Address |
|---|---|
| Pyth Pro verifier (`PythLazer`) | `0xACeA761c27A909d4D3895128EBe6370FDE2dF481` |
| USDC (native) | `0xaf88d065e77c8cC2239327C5EDb3A432268e5831` |
| UMA Optimistic Oracle V3 | `0xa6147867264374F324524E30C02C331cF28aa879` |

## Arbitrum Sepolia (421614) — testnet

**Official Bazaar testnet deployment: live**, built from the contracts tagged `v1.0.0-rc10`. Its USDC is a faucet token, its UMA oracle a mock, and its prices come from the testnet's own price signer rather than from Pyth (see [Prices](#testnet-prices)), so nothing on it has value. Every contract below has verified source on [Arbiscan](https://sepolia.arbiscan.io).

| Contract | Address | Deployed in block |
|---|---|---|
| `BazaarFactory` | `0x76eE437E1EB1f1BfbfADF9A9D182a90f0B4B367f` | 333847242 |
| `BazaarPairTerminator` | `0x2D00D7D1cF7D455225F1C845Fd4011F2A5B1b0A4` | 333847240 |
| `BazaarOracle` | `0x5Abec2413C68933d39AE8b114598999b6B4df13C` | 333847229 |
| `BazaarPairLens` | `0x57aeAb795A399F857c2fe31FE65b6dca0c09F0Ff` | 333847236 |
| `BazaarPair` implementation | `0xd0Ca3c957B1f062fF22Dcd7DE998Ba37cdaF1C33` | 333847232 |

Markets are discoverable from the factory as on mainnet (`getAllPairs()` / `getPairAddress(pairId)`). The testnet's [subgraph](https://github.com/liberta-labs/bazaar/tree/master/subgraph), which indexes markets, orders, positions and history, is published on The Graph Network. Studio's endpoint serves version v0.2.0, which indexes this deployment; the version published on the network, which the gateway serves, still indexes the [previous deployment](#previous-testnet-deployment-v100-rc9) until v0.2.0 is published there:

| Endpoint | URL |
|---|---|
| Subgraph ID | `Ho7ManQoDpxu9dHN1D9JcYYBmtuCbDUeMAsFmy2d6Tdg` ([Graph Explorer](https://thegraph.com/explorer/subgraphs/Ho7ManQoDpxu9dHN1D9JcYYBmtuCbDUeMAsFmy2d6Tdg?view=Query&chain=arbitrum-one)) |
| Network gateway (API key in an `Authorization: Bearer` header) | `https://gateway.thegraph.com/api/subgraphs/id/Ho7ManQoDpxu9dHN1D9JcYYBmtuCbDUeMAsFmy2d6Tdg` |
| Studio development endpoint (keyless, rate-limited) | `https://api.studio.thegraph.com/query/1764016/bazaar-arbitrum-sepolia/version/latest` |

The twelve external libraries, as recorded in `deployments/421614/libraries.args` by deploy step 1:

| Library | Address |
|---|---|
| `InsuranceVaultLib` | `0x9c311D5D312E2F5559bDB7f041c5e3F1BCC35BcB` |
| `LiquidationLib` | `0xdAe0d9df23A9bA178aD8325D2d4874a9F7fd5eE9` |
| `OrderManagementLib` | `0x9cCB766378708391D22b3ee21684C97b58EC0ef7` |
| `AdlLib` | `0xAeb47509b8f09735B46B1bA1811Dd0a16a5AfD9f` |
| `MatchingEngineLib` | `0x326Ec21B6cda4Dce3B7737503E55DD1e41E5bc54` |
| `CollateralLib` | `0xF44423f54cAECF4b3Fb2Bfd855e3550a7E3a3698` |
| `RiskParamsLib` | `0xE49Bf74f474b2A776d2b1F762148dF262ae5C1a1` |
| `FundingLib` | `0xeAcE0Bc167396a754d6cD28cCcb09F04fEa0b036` |
| `TerminationLib` | `0xaD8f9e427172FE78d5a7e4737e3192338a33F94a` |
| `MetaTxLib` | `0x4C84DEE4c61aEa79882C124ad7Ad099700E1b524` |
| `VaultHealthLib` | `0x971d23392d12965CBC018b9BfDDCac14E495F06f` |
| `ClaimTextLib` | `0xC3E06B98E045326B4a9236AE10463A5f5E50cB1e` |

External dependencies on Arbitrum Sepolia:

| Contract | Address |
|---|---|
| Price verifier | `0xed1b9fC99B982f8332075C26863aE95dB09CA792`, an **`OwnedMockPythLazer`**: it checks an update exactly as Pyth's `PythLazer` does, but trusts only the testnet's price signer `0xAb47bCF4c133d435d9209e97Abd18FcC36F5DB2a`, charges no fee, and is owned by the deploying account, which alone can change its signer set |
| USDC (testnet) | `0xF8Cd1297F9C4F12b5855039B32b201C147373296`, a **`TestnetUSDC`** faucet token, so the testnet has enough USDC to list pairs and trade: anyone can call `claim()` for 10,000 USDC once every 24 hours per address, and the deploying account, its owner, mints any amount. Like USDC it has 6 decimals and an ERC-2612 permit |
| UMA OOv3 | `0x2312B48ef3A849F60A9196586Ff8BE4901ffBfe6`, a **mock** (`OwnedMockOptimisticOracleV3`) owned by the deploying account, which alone can force-settle assertions, resolve disputes, and set the identifier whitelist and minimum bond (Bazaar's assertions set their own liveness periods). UMA no longer supports an OOv3 on Arbitrum Sepolia, so the testnet runs on this mock |

On the testnet a listing or a termination claim therefore settles after its liveness, as on mainnet, unless the deploying account force-settles it sooner, and a disputed claim is resolved by that account rather than by UMA's voters.

<a id="testnet-prices"></a>
### Prices

The testnet's price signer reads each market's price from a Hyperliquid perpetual, signs it with the key its verifier trusts, and serves it with Pyth Pro's API at `https://bazaar-price-signer.fly.dev`: the price stream, the latest-price and one-second history requests, and the symbols registry, with no token. A keeper, bot or SDK client uses it by pointing its Pyth Pro endpoint there, and markets keep their Pyth Pro feed IDs. Updates Pyth signs do not verify on this deployment, and the signer's would not verify against Pyth Pro's verifier.

| Feeds | Priced |
|---|---|
| 1 BTC, 2 ETH, 13 DOGE, 66 ZEC, 200 XMR, 500 MOODENG | around the clock |
| 1314 NVDA, 1435 TSLA, 1436 TSM, 1294 MSTR, 2289 HIMS, 3314 SPCX, 3437 SKHY | from Sunday 20:00 to Friday 20:00 New York time, Pyth Pro's span for a US stock across its four sessions; market holidays are not observed |

A market the signer does not price never gets a price, so only these can be listed here. The signer keeps 60 hours of one-second history in memory and starts empty after a restart; a settlement that needs an older second falls back to the pair's stored price after its grace period.

A [self-deployment](../guide/deployment.md) on Arbitrum Sepolia deploys its own `TestnetUSDC` and mock oracle the same way, and uses Pyth Pro's verifier (`0xACeA761c27A909d4D3895128EBe6370FDE2dF481`) unless `SEPOLIA_PRICE_SIGNER` names a signer of its own. With `SEPOLIA_OFFICIAL_USDC=true` it uses Circle's test USDC, `0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d`, instead, to rehearse the mainnet deployment against the real token; Circle's faucet pays out only small amounts.

### Previous testnet deployment (`v1.0.0-rc9`)

The deployment built from `v1.0.0-rc9` on 2026-11-11 is still on chain, on Pyth Pro prices, but the Bazaar app, its price board, relayer, keeper, market maker and bots have moved to the deployment above; only the version of the subgraph published on The Graph Network still indexes it, until v0.2.0 is published there. It lists markets the testnet's signer cannot price, such as SPY and QQQ, which stay on it, and its contracts still answer anyone who calls them directly. Its libraries are the ones `deployments/421614/libraries.args` records at that tag.

| Contract | Address | Deployed in block |
|---|---|---|
| `BazaarFactory` | `0x9f077B7D49EE7B451ae0858e391dC6960F144612` | 328418565 |
| `BazaarPairTerminator` | `0x59F836254D3781A06d2Af7270ea8697c8c7De4e8` | 328418562 |
| `BazaarOracle` | `0x1E4686fA4855ac3E17E4afd80645d64D4A9D0fA7` | 328418550 |
| `BazaarPairLens` | `0xe312AB284aCCC358dd49e4C66B20E618e4f5B931` | 328418558 |
| `BazaarPair` implementation | `0xfb3bF4205E181f436f778BcAC21Df9a1c20556A3` | 328418554 |
| Pyth Pro verifier (`PythLazer`) | `0xACeA761c27A909d4D3895128EBe6370FDE2dF481` | |
| USDC (`TestnetUSDC`) | `0x1c606254587567EfaFED89ac39ad794377AAa836` | |
| UMA OOv3 (`OwnedMockOptimisticOracleV3`) | `0xc281D6CeD90Ec5eD1Ea5c8666783663d04590Aa3` | |

## Anvil (31337)

`make deploy-anvil` deploys `MockPythLazer` (which trusts a public test signing key, so anyone on the chain can sign a price), `MockUSDC` (mints 10,000 to your wallet), and `MockOptimisticOracleV3` (Bazaar's assertions set their own liveness periods), and etches `MockArbSys` at the `ArbSys` precompile address (`0x64`). Forge deploys the twelve libraries itself in the same run, so no `libraries.args` record is kept for anvil. The Bazaar protocol addresses, with the `MockUSDC` and `MockOptimisticOracleV3` addresses, are written to `.anvil-addresses`, which the other anvil make targets read.

External-dependency configuration for every network lives in `script/HelperConfig.s.sol`.
