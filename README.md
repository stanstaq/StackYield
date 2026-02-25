# StackYield

An automated market maker (AMM) on Stacks that tokenizes Bitcoin stacking rewards into synthetic yield derivatives. Users deposit STX, receive sySTX tokens backed by protocol-native stacking output, and earn yield distributed across stacking epochs.

---

## Overview

StackYield converts illiquid stacking rewards into a tradeable yield token. When a user deposits STX, the protocol mints sySTX at the current exchange rate. As stacking rewards are injected each epoch, the STX backing per sySTX increases, accruing yield to all holders. A constant-product AMM pool for the STX/sySTX pair provides instant liquidity for users who want to enter or exit without waiting for a lock period to expire.

---

## Features

- **Synthetic yield token (sySTX):** SIP-010 fungible token minted 1:1 with STX at deposit, appreciating in value as rewards accumulate.
- **Epoch-based reward distribution:** Rewards are streamed per block over a ~2100-block stacking cycle and claimable at any time.
- **Constant-product AMM:** STX/sySTX pool with combined 0.5% swap fee (0.3% protocol + 0.2% LP).
- **LP token (sySTX-LP):** Proportional share of pool reserves, mintable and redeemable via add/remove liquidity.
- **Configurable lock periods:** Depositors can opt into a lock period; withdrawals are blocked until the lock expires.
- **Operator reward injection:** Whitelisted operators or the contract owner can inject stacking rewards each epoch.
- **Protocol fee collection:** Accrued fees sweep to a configurable treasury address.
- **Emergency pause:** Owner can halt all user-facing functions instantly.

---

## Contract Functions

### SIP-010 Read-Only

| Function | Parameters | Description |
|---|---|---|
| `get-name` | — | Returns the token name `"Synthetic Yield STX"`. |
| `get-symbol` | — | Returns the ticker `"sySTX"`. |
| `get-decimals` | — | Returns `6`. |
| `get-token-uri` | — | Returns the token metadata URI. |
| `get-balance` | `who: principal` | Returns the sySTX balance of `who`. |
| `get-total-supply` | — | Returns the total sySTX in circulation. |

### Protocol State Read-Only

| Function | Parameters | Description |
|---|---|---|
| `get-exchange-rate` | — | Current sySTX-per-STX rate scaled by `1e8`. |
| `get-total-stx-deposited` | — | Total STX held by the protocol (net of fees). |
| `get-current-epoch` | — | Active epoch index. |
| `get-epoch-info` | `epoch: uint` | Reward record for a specific epoch. |
| `get-user-deposit` | `user: principal` | Deposit record for a user. |
| `get-lp-position` | `provider: principal` | LP position record for a provider. |
| `get-pool-state` | — | STX reserve, sySTX reserve, LP supply, and initialization flag. |
| `get-protocol-stats` | — | Aggregate protocol metrics in a single response tuple. |
| `get-pending-rewards` | `user: principal` | Unclaimed STX rewards accrued to a user. |
| `quote-deposit` | `stx-amount: uint` | Preview sySTX minted for a given STX deposit. |
| `quote-withdraw` | `systx-amount: uint` | Preview STX returned for a given sySTX burn. |
| `quote-swap-stx-for-systx` | `stx-in: uint` | AMM output quote for STX → sySTX. |
| `quote-swap-systx-for-stx` | `systx-in: uint` | AMM output quote for sySTX → STX. |

### Public: Core Protocol

#### `deposit`

```
(deposit (stx-amount uint) (lock-blocks uint))
```

Transfers `stx-amount` microSTX from the caller into the contract, deducts the protocol fee, mints the proportional sySTX amount, and records a lock expiry of `stacks-block-height + lock-blocks`. Minimum deposit is 1 STX (1,000,000 microSTX); maximum cumulative deposit per user is 500,000 STX.

Returns `(ok systx-minted)`.

---

#### `withdraw`

```
(withdraw (systx-amount uint))
```

Burns `systx-amount` sySTX from the caller, computes the equivalent STX at the current exchange rate, deducts the protocol fee, and transfers net STX back to the caller. Reverts if the caller's lock period has not expired.

Returns `(ok net-stx)`.

---

#### `claim-rewards`

```
(claim-rewards)
```

Flushes the global reward accumulator, calculates all pending STX rewards for the caller, zeroes out the snapshot (reentrancy guard), and transfers the rewards. Reverts if there are no pending rewards.

Returns `(ok pending-rewards)`.

---

#### `transfer`

```
(transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
```

SIP-010 compliant transfer. Updates reward snapshots for both sender and recipient before moving the sySTX balance so yield accounting stays consistent. Only callable by the token holder (`tx-sender` must equal `sender`).

Returns `(ok true)`.

---

### Public: AMM

#### `initialize-pool`

```
(initialize-pool (stx-amount uint) (systx-amount uint))
```

Seeds the STX/sySTX pool for the first time. Issues `sqrt(stx-amount * systx-amount)` LP tokens to the initializer and sets the constant-product invariant `k`. Can only be called once.

Returns `(ok lp-tokens)`.

---

#### `add-liquidity`

```
(add-liquidity (stx-amount uint) (systx-max uint) (min-lp-tokens uint))
```

Adds liquidity to an initialized pool. The required sySTX amount is computed from the current reserve ratio. Reverts if the required sySTX exceeds `systx-max` or if the resulting LP tokens fall below `min-lp-tokens` (slippage guards).

Returns `(ok lp-tokens)`.

---

#### `remove-liquidity`

```
(remove-liquidity (lp-amount uint) (min-stx uint) (min-systx uint))
```

Burns `lp-amount` LP tokens and returns the proportional share of STX and sySTX reserves. Reverts if either output falls below the specified minimums.

Returns `(ok { stx-out, systx-out })`.

---

#### `swap-stx-for-systx`

```
(swap-stx-for-systx (stx-in uint) (min-systx-out uint))
```

Constant-product swap from STX to sySTX. Combined fee of 0.5% is deducted from `stx-in` before computing output. Reverts if output is below `min-systx-out`.

Returns `(ok systx-out)`.

---

#### `swap-systx-for-stx`

```
(swap-systx-for-stx (systx-in uint) (min-stx-out uint))
```

Constant-product swap from sySTX to STX. Same 0.5% combined fee applies. Reverts if output is below `min-stx-out`.

Returns `(ok stx-out)`.

---

### Public: Epoch Management

#### `advance-epoch`

```
(advance-epoch)
```

Finalizes the current epoch record and opens a new one. Callable by anyone once `EPOCH-LENGTH` (2100) blocks have elapsed since the epoch start. Resets the reward rate to zero; the next `inject-rewards` call re-establishes it.

Returns `(ok next-epoch)`.

---

### Public: Operator

#### `inject-rewards`

```
(inject-rewards (amount uint))
```

Callable by the contract owner or any approved operator. Transfers `amount` microSTX into the contract, adds it to the STX backing pool, and sets the per-block reward emission rate for the remainder of the current epoch. Updates the exchange rate.

Returns `(ok amount)`.

---

### Admin: Governance

| Function | Parameters | Description |
|---|---|---|
| `set-paused` | `paused: bool` | Pause or unpause all user-facing functions. Owner only. |
| `set-treasury` | `new-treasury: principal` | Update the address that receives collected protocol fees. Owner only. |
| `set-operator` | `operator: principal`, `approved: bool` | Grant or revoke reward injection rights for an address. Owner only. |
| `collect-fees` | — | Sweep all accrued protocol fees to the treasury. Owner only. Returns `(ok fees)`. |

---

## Error Codes

| Code | Constant | Cause |
|---|---|---|
| u1000 | `ERR-NOT-AUTHORIZED` | Caller is not the owner or approved operator. |
| u1001 | `ERR-PAUSED` | Contract is paused. |
| u1002 | `ERR-ZERO-AMOUNT` | A required amount is zero. |
| u1003 | `ERR-INSUFFICIENT-BALANCE` | Caller balance too low. |
| u1004 | `ERR-INSUFFICIENT-LIQUIDITY` | Pool or protocol reserve too low. |
| u1005 | `ERR-SLIPPAGE-TOO-HIGH` | Swap or liquidity output below minimum. |
| u1006 | `ERR-INVALID-POOL` | Pool is not initialized. |
| u1007 | `ERR-EPOCH-NOT-ENDED` | Epoch length has not elapsed. |
| u1008 | `ERR-ALREADY-CLAIMED` | Reward already claimed for epoch. |
| u1009 | `ERR-NO-REWARDS` | No rewards to claim or collect. |
| u1010 | `ERR-INVALID-PARAMETER` | Parameter outside allowed range. |
| u1011 | `ERR-POOL-EXISTS` | Pool already initialized. |
| u1012 | `ERR-BELOW-MIN-DEPOSIT` | Deposit below 1 STX minimum. |
| u1013 | `ERR-OVER-MAX-DEPOSIT` | Deposit would exceed 500,000 STX user cap. |
| u1014 | `ERR-LOCK-PERIOD-ACTIVE` | Withdrawal attempted before lock expiry. |
| u1015 | `ERR-MATH-OVERFLOW` | Division by zero or arithmetic overflow. |

---

## Token Parameters

| Parameter | Value |
|---|---|
| Name | Synthetic Yield STX |
| Symbol | sySTX |
| Decimals | 6 |
| Protocol fee | 0.30% (30 bps) |
| LP fee | 0.20% (20 bps) |
| Total swap fee | 0.50% (50 bps) |
| Epoch length | 2100 Stacks blocks |
| Minimum deposit | 1 STX (1,000,000 microSTX) |
| Maximum deposit | 500,000 STX per user |
| Precision factor | 1e8 |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- Node.js 18+ (optional, for frontend tooling)

### Install Clarinet

```bash
brew install clarinet
```

Or via the official installer:

```bash
curl -L https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64.tar.gz | tar xz
sudo mv clarinet /usr/local/bin
```

### Clone and set up the project

```bash
git clone https://github.com/your-org/stackyield.git
cd stackyield
clarinet check
```

### Run tests

```bash
clarinet test
```

### Start a local devnet console

```bash
clarinet console
```

---

## Deployment

### Local devnet

```bash
clarinet devnet start
```

Clarinet will deploy all contracts defined in `Clarinet.toml` to the local devnet automatically.

### Testnet

1. Export your deployer mnemonic:

```bash
export MNEMONIC="your twelve word seed phrase here"
```

2. Deploy using the Stacks CLI:

```bash
stx deploy_contract stackyield ./contracts/stackyield.clar \
  --testnet \
  --fee 2000 \
  --keychain "$MNEMONIC"
```

3. Verify deployment on the [Stacks Explorer (testnet)](https://explorer.hiro.so/?chain=testnet).

### Mainnet

1. Audit the contract and confirm all constants (`PROTOCOL-FEE-BPS`, `MAX-DEPOSIT`, `CONTRACT-OWNER`) before deployment.

2. Deploy with a production keychain:

```bash
stx deploy_contract stackyield ./contracts/stackyield.clar \
  --mainnet \
  --fee 10000 \
  --keychain "$MNEMONIC"
```

3. After deployment, seed the first epoch by calling `inject-rewards` from an approved operator wallet and call `initialize-pool` with the initial STX and sySTX liquidity amounts.

---

## Post-Deployment Checklist

- [ ] Confirm `CONTRACT-OWNER` is set to the intended deployer address.
- [ ] Call `set-treasury` to point fees to the correct multisig or DAO address.
- [ ] Call `set-operator` for any automated reward injection bots.
- [ ] Call `initialize-pool` with seed liquidity.
- [ ] Call `inject-rewards` at the start of each stacking epoch.
- [ ] Monitor `get-protocol-stats` to verify reward rate and exchange rate updates.

---

## License

MIT