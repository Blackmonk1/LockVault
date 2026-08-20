# LockVault — Time-Locked Multi-Asset Staking Protocol

LockVault is a staking protocol where users deposit whitelisted ERC-20 tokens for fixed durations in exchange for `VaultToken` (VLT) reward tokens. Rewards accrue linearly over the lock period and are multiplied by the chosen lock tier. Holding a soulbound `MembershipNFT` grants an additional bonus applied at claim time. Users who need early access can emergency-withdraw, forfeiting 50% of accrued rewards to a protocol treasury.

---

## Contracts

| Contract | Description |
|---|---|
| `VaultToken` | ERC-20 reward token with a 10M hard cap, minted exclusively by `LockVault` |
| `MembershipNFT` | Soulbound ERC-721 with Bronze, Silver, and Gold tiers |
| `MockPriceFeed` | Chainlink `AggregatorV3Interface` mock for USD price data |
| `MockERC20` | Simple mintable ERC-20 used as a staking token in tests and deployment |
| `LockVault` | Core staking contract — whitelisting, locking, rewards, emergency withdrawal, TVL |

---

## Design Decisions

### Access Control — `Ownable`

`Ownable` from OpenZeppelin v5 was chosen over `AccessControl` because the protocol has a single privileged role: the admin. Admin functions are limited to whitelisting tokens, setting the reward rate, and updating the treasury address. `AccessControl` would be appropriate if distinct roles were needed (e.g. a separate token manager vs rate admin), but for this scope `Ownable` is simpler, cheaper to deploy, and easier to reason about.

**Trade-off:** A single owner is a centralisation risk. In production this address should be a multi-sig (e.g. Gnosis Safe). Ownership can be transferred after deployment.

---

### NFT Minting Authorization — Owner-Only

`MembershipNFT.mint` is restricted to the contract owner via `onlyOwner`.

**Trust model:** The owner is fully trusted to decide who receives a membership and at what tier. This mirrors real-world KYC and community-gating patterns where eligibility criteria live off-chain.

**Trade-offs:**
- Simple, auditable, minimal attack surface
- Owner can correct mistakes
- Centralised — a compromised owner can hand out Gold memberships arbitrarily
- No on-chain verifiability of how memberships were earned

An alternative would be a separate `MembershipManager` contract that verifies on-chain criteria (e.g. minimum stake over time). This would be more trustless but significantly more complex, and the trade-off is not worth it at this stage.

---

### Stake Data Structure

```solidity
struct Stake {
    address token;
    uint256 amount;
    LockTier lockTier;
    uint256 startTimestamp;
    bool claimed;
}

mapping(address => Stake[]) private _stakes;
```

Each user has a dynamic array of `Stake` structs. This allows multiple concurrent stakes across different tokens and durations without an artificial cap. The `claimed` flag is used instead of deletion — deleting would shift array indices and break any external references to stake positions by index. Setting `amount = 0` alongside `claimed = true` provides a second layer of protection against double-withdrawal even if `claimed` were somehow bypassed.

The `MemberInfo` struct in `MembershipNFT` packs `tier` and `uint96 tokenId` into a single storage slot, saving one storage read per membership lookup.

---

### Reward Calculation and Precision

```
reward = amount × baseRewardRate × elapsed × lockMultiplier × (100 + bonusBps)
         ─────────────────────────────────────────────────────────────────────
                         PRECISION × MULT_DENOM × 100
```

All multiplications are accumulated before a single division at the end. This eliminates the divide-before-multiply precision loss that would otherwise occur if intermediate results were divided first.

- `baseRewardRate` is expressed as reward tokens per second per full token staked, scaled by `1e18` (PRECISION). A rate of `1e9` means 1 nano-VLT per second per staked token.
- Lock multipliers are stored as integers scaled by 10 (`1x → 10`, `2.5x → 25`, `6x → 60`) to avoid floating point.
- Membership bonuses are integer percentages (`10`, `25`, `50`) folded into the numerator as `(100 + bonusBps)` so they require no additional division.
- All arithmetic uses Solidity 0.8.x built-in overflow checks.
- Rounding is always down (Solidity default). Users may receive 1 wei less than the theoretical maximum — this is predictable and acceptable.

---

### Edge Cases

| Scenario | Handling |
|---|---|
| Stake 0 tokens | Reverts with `LockVault__ZeroAmount` |
| Delist token with active stakes | `whitelisted` flag is only checked on new stakes. Existing stakes can still `withdraw` and `emergencyWithdraw` — the contract does not re-check whitelist status on exit |
| Reward token cap reached mid-claim | `_mintReward` caps the minted amount to remaining supply and mints the lesser amount without reverting, ensuring users can always recover their staked principal |
| Oracle returns zero or negative price | `getTotalValueLocked` skips the token with a `price <= 0` check to avoid corrupting TVL |
| Oracle returns uninitialized feed | `updatedAt == 0` check skips feeds that have never been updated |
| Re-entrancy on withdrawal | Checks-Effects-Interactions: `claimed = true` and `amount = 0` are set before all external calls. A malicious ERC-20 callback would see `claimed = true` and revert on a second attempt |

---

## Security Considerations

| Attack Vector | Mitigation |
|---|---|
| Re-entrancy on `withdraw` / `emergencyWithdraw` | CEI pattern: all state mutations occur before external `safeTransfer` and `mint` calls |
| Re-entrancy on `stake` | State and event emitted before `safeTransferFrom`; a malicious token cannot corrupt stake records |
| Soulbound bypass | `_update` override in ERC-721 runs on every transfer path including `safeTransferFrom` and `transferFrom` |
| Reward rate manipulation | `baseRewardRate` is owner-only; rewards are calculated against `block.timestamp` at withdrawal time, not set at deposit |
| Oracle manipulation | `MockPriceFeed` is for testing only. In production, replace with a Chainlink aggregator and add a staleness threshold check on `updatedAt`. The `AggregatorV3Interface` is identical so no contract changes are needed — only the address |
| Whitelist spam / DoS | `whitelistToken` is owner-only; the whitelist array cannot be bloated by external actors |
| Integer overflow | Solidity 0.8.x built-in overflow protection on all arithmetic |

---

## Dependencies

| Dependency | Version | Justification |
|---|---|---|
| `openzeppelin-contracts` | v5.x | Battle-tested ERC-20, ERC-721, Ownable. Avoids re-implementing token standards. `SafeERC20` handles non-standard ERC-20 return values. |

No other external libraries are used.

---

## Project Structure

```
lockvault/
├── src/
│   ├── VaultToken.sol
│   ├── MembershipNFT.sol
│   ├── MockPriceFeed.sol
│   ├── MockERC20.sol
│   └── LockVault.sol
├── test/
│   └── LockVault.t.sol
├── script/
│   └── Deploy.s.sol
├── lib/
│   └── openzeppelin-contracts/
├── .gitignore
├── .env.example
├── foundry.toml
└── README.md
```

---

## Setup & Run Instructions

### Prerequisites

Install Foundry:
```bash
curl -L https://foundry.paradigm.xyz | bash
foundryup
```

### Install Dependencies

```bash
forge install OpenZeppelin/openzeppelin-contracts@v5.0.0 --no-commit
```

### Compile

```bash
forge build
```

### Test

```bash
forge test -vv
```

Run a specific test:
```bash
forge test --match-test test_MembershipBonus_Gold -vvv
```

Run fuzz tests with a higher run count:
```bash
forge test --match-test testFuzz -vv --fuzz-runs 10000
```

### Deploy (Local Anvil)

```bash
# Start local node
anvil

# Copy and fill in env
cp .env.example .env

# Deploy
forge script script/Deploy.s.sol --rpc-url http://localhost:8545 --broadcast
```

### Deploy (Sepolia Testnet)

```bash
# .env
PRIVATE_KEY=0x...
SEPOLIA_RPC_URL=https://sepolia.infura.io/v3/YOUR_KEY
ETHERSCAN_KEY=YOUR_KEY

forge script script/Deploy.s.sol \
  --rpc-url $SEPOLIA_RPC_URL \
  --broadcast \
  --verify \
  --etherscan-api-key $ETHERSCAN_KEY
```

### Environment Variables

```bash
PRIVATE_KEY=           # deployer private key
MAINNET_RPC_URL=       # mainnet RPC endpoint
SEPOLIA_RPC_URL=       # sepolia RPC endpoint
ETHERSCAN_KEY=         # for contract verification
```

---

## Lock Tiers

| Tier | Duration | Base Multiplier |
|---|---|---|
| `ThirtyDays` | 30 days | 1x |
| `NinetyDays` | 90 days | 2.5x |
| `OneEightyDays` | 180 days | 6x |

## Membership Bonuses

| Tier | Bonus | Applied |
|---|---|---|
| Bronze | +10% | At claim time |
| Silver | +25% | At claim time |
| Gold | +50% | At claim time |

Bonuses are applied at claim time, not deposit time — a user who receives an NFT mid-stake benefits from the bonus on withdrawal.