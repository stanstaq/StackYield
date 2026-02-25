;; StackYield - AMM for Synthetic Bitcoin Stacking Yield Derivatives
;; Tokenizes stacking rewards into tradeable yield tokens backed by protocol-native STX stacking output.
;; Users deposit STX, receive sySTX (synthetic yield tokens), and earn yield from stacking rewards.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED        (err u1000))
(define-constant ERR-PAUSED                (err u1001))
(define-constant ERR-ZERO-AMOUNT           (err u1002))
(define-constant ERR-INSUFFICIENT-BALANCE  (err u1003))
(define-constant ERR-INSUFFICIENT-LIQUIDITY (err u1004))
(define-constant ERR-SLIPPAGE-TOO-HIGH     (err u1005))
(define-constant ERR-INVALID-POOL          (err u1006))
(define-constant ERR-EPOCH-NOT-ENDED       (err u1007))
(define-constant ERR-ALREADY-CLAIMED       (err u1008))
(define-constant ERR-NO-REWARDS            (err u1009))
(define-constant ERR-INVALID-PARAMETER     (err u1010))
(define-constant ERR-POOL-EXISTS           (err u1011))
(define-constant ERR-BELOW-MIN-DEPOSIT     (err u1012))
(define-constant ERR-OVER-MAX-DEPOSIT      (err u1013))
(define-constant ERR-LOCK-PERIOD-ACTIVE    (err u1014))
(define-constant ERR-MATH-OVERFLOW         (err u1015))

;; Precision factor (8 decimal places)
(define-constant PRECISION u100000000)

;; Stacking epoch length in Stacks blocks (~2100 blocks per cycle)
(define-constant EPOCH-LENGTH u2100)

;; Protocol fee in basis points (30 bps = 0.3%)
(define-constant PROTOCOL-FEE-BPS u30)

;; LP fee in basis points (20 bps = 0.2%)
(define-constant LP-FEE-BPS u20)

;; Minimum deposit: 1 STX in microSTX
(define-constant MIN-DEPOSIT u1000000)

;; Maximum deposit per user: 500,000 STX in microSTX
(define-constant MAX-DEPOSIT u500000000000)

;; BPS denominator
(define-constant BPS-DENOM u10000)

;; sySTX token metadata
(define-constant TOKEN-NAME "Synthetic Yield STX")
(define-constant TOKEN-SYMBOL "sySTX")
(define-constant TOKEN-DECIMALS u6)
(define-constant TOKEN-URI (some u"https://stackyield.finance/token/systx"))

;; ---------------------------------------------------------------------------
;; Data Variables
;; ---------------------------------------------------------------------------

(define-data-var contract-paused bool false)
(define-data-var current-epoch uint u0)
(define-data-var epoch-start-block uint stacks-block-height)
(define-data-var total-stx-deposited uint u0)
(define-data-var total-systx-supply uint u0)
(define-data-var total-rewards-distributed uint u0)
(define-data-var protocol-fee-accrued uint u0)
(define-data-var treasury principal CONTRACT-OWNER)
(define-data-var current-exchange-rate uint PRECISION) ;; sySTX per STX, starts 1:1

;; AMM pool state
(define-data-var pool-stx-reserve uint u0)
(define-data-var pool-systx-reserve uint u0)
(define-data-var pool-lp-total-supply uint u0)
(define-data-var pool-initialized bool false)
(define-data-var pool-k uint u0) ;; constant product k = x * y

;; Yield accumulator (reward per sySTX token, scaled by PRECISION)
(define-data-var reward-per-token-stored uint u0)
(define-data-var last-reward-block uint u0)
(define-data-var reward-rate uint u0) ;; rewards per block (microSTX scaled)

;; ---------------------------------------------------------------------------
;; Fungible Tokens
;; ---------------------------------------------------------------------------

;; sySTX - synthetic yield-bearing STX token
(define-fungible-token sySTX)

;; LP token for the STX/sySTX AMM pool
(define-fungible-token sySTX-LP)

;; ---------------------------------------------------------------------------
;; Maps
;; ---------------------------------------------------------------------------

;; User deposit records
(define-map user-deposits
  { user: principal }
  {
    stx-deposited:    uint,  ;; total STX deposited (microSTX)
    systx-minted:     uint,  ;; sySTX tokens received
    deposit-block:    uint,  ;; block of last deposit
    lock-until-block: uint,  ;; cannot withdraw before this block
    reward-debt:      uint   ;; for yield calculation
  }
)

;; LP positions in the AMM pool
(define-map lp-positions
  { provider: principal }
  {
    lp-tokens:      uint,  ;; LP token balance
    stx-provided:   uint,  ;; STX contributed
    systx-provided: uint,  ;; sySTX contributed
    entry-block:    uint
  }
)

;; Per-epoch reward records
(define-map epoch-rewards
  { epoch: uint }
  {
    total-rewards:    uint,   ;; total STX rewards for this epoch
    reward-per-token: uint,   ;; cumulative reward per sySTX token
    start-block:      uint,
    end-block:        uint,
    finalized:        bool
  }
)

;; Per-user per-epoch claim tracking
(define-map user-epoch-claims
  { user: principal, epoch: uint }
  { claimed: bool, amount: uint }
)

;; Reward snapshots per user
(define-map user-reward-snapshots
  { user: principal }
  {
    reward-per-token-paid: uint,
    pending-rewards:       uint
  }
)

;; Operator whitelist for reward injection
(define-map approved-operators
  { operator: principal }
  { approved: bool }
)

;; ---------------------------------------------------------------------------
;; Read-Only: SIP-010 Token Interface
;; ---------------------------------------------------------------------------

(define-read-only (get-name)
  (ok TOKEN-NAME)
)

(define-read-only (get-symbol)
  (ok TOKEN-SYMBOL)
)

(define-read-only (get-decimals)
  (ok TOKEN-DECIMALS)
)

(define-read-only (get-token-uri)
  (ok TOKEN-URI)
)

(define-read-only (get-balance (who principal))
  (ok (ft-get-balance sySTX who))
)

(define-read-only (get-total-supply)
  (ok (ft-get-supply sySTX))
)

;; ---------------------------------------------------------------------------
;; Read-Only: Protocol State
;; ---------------------------------------------------------------------------

(define-read-only (get-exchange-rate)
  (var-get current-exchange-rate)
)

(define-read-only (get-total-stx-deposited)
  (var-get total-stx-deposited)
)

(define-read-only (get-current-epoch)
  (var-get current-epoch)
)

(define-read-only (get-epoch-info (epoch uint))
  (map-get? epoch-rewards { epoch: epoch })
)

(define-read-only (get-user-deposit (user principal))
  (map-get? user-deposits { user: user })
)

(define-read-only (get-lp-position (provider principal))
  (map-get? lp-positions { provider: provider })
)

(define-read-only (get-pool-state)
  {
    stx-reserve:     (var-get pool-stx-reserve),
    systx-reserve:   (var-get pool-systx-reserve),
    lp-total-supply: (var-get pool-lp-total-supply),
    initialized:     (var-get pool-initialized)
  }
)

(define-read-only (get-protocol-stats)
  {
    total-stx-deposited:       (var-get total-stx-deposited),
    total-systx-supply:        (var-get total-systx-supply),
    total-rewards-distributed: (var-get total-rewards-distributed),
    protocol-fee-accrued:      (var-get protocol-fee-accrued),
    current-epoch:             (var-get current-epoch),
    exchange-rate:             (var-get current-exchange-rate),
    paused:                    (var-get contract-paused)
  }
)

(define-read-only (get-pending-rewards (user principal))
  (let (
    (snapshot (default-to
      { reward-per-token-paid: u0, pending-rewards: u0 }
      (map-get? user-reward-snapshots { user: user })
    ))
    (user-balance (ft-get-balance sySTX user))
    (current-rpt  (var-get reward-per-token-stored))
  )
    (if (is-eq user-balance u0)
      u0
      (let (
        (earned-per-token
          (if (> current-rpt (get reward-per-token-paid snapshot))
            (- current-rpt (get reward-per-token-paid snapshot))
            u0
          )
        )
        (earned (/ (* user-balance earned-per-token) PRECISION))
      )
        (+ earned (get pending-rewards snapshot))
      )
    )
  )
)

;; Quote how much sySTX you receive for depositing stx-amount
(define-read-only (quote-deposit (stx-amount uint))
  (let (
    (rate (var-get current-exchange-rate))
  )
    ;; systx = stx * PRECISION / rate
    (/ (* stx-amount PRECISION) rate)
  )
)

;; Quote how much STX you receive for burning systx-amount
(define-read-only (quote-withdraw (systx-amount uint))
  (let (
    (rate (var-get current-exchange-rate))
  )
    ;; stx = systx * rate / PRECISION
    (/ (* systx-amount rate) PRECISION)
  )
)

;; AMM quote: how much output token for a given input (STX -> sySTX)
(define-read-only (quote-swap-stx-for-systx (stx-in uint))
  (amm-get-output
    stx-in
    (var-get pool-stx-reserve)
    (var-get pool-systx-reserve)
  )
)

;; AMM quote: how much output token for a given input (sySTX -> STX)
(define-read-only (quote-swap-systx-for-stx (systx-in uint))
  (amm-get-output
    systx-in
    (var-get pool-systx-reserve)
    (var-get pool-stx-reserve)
  )
)

;; ---------------------------------------------------------------------------
;; Private: Math Helpers
;; ---------------------------------------------------------------------------

;; Constant-product AMM output with combined fee deduction.
;; out = (reserve-out * amount-in-after-fee) / (reserve-in * BPS-DENOM + amount-in-after-fee)
(define-private (amm-get-output (amount-in uint) (reserve-in uint) (reserve-out uint))
  (if (or (is-eq reserve-in u0) (is-eq reserve-out u0))
    (ok u0)
    (let (
      (fee-bps            (+ PROTOCOL-FEE-BPS LP-FEE-BPS))
      (amount-after-fee   (* amount-in (- BPS-DENOM fee-bps)))
      (numerator          (* amount-after-fee reserve-out))
      (denominator        (+ (* reserve-in BPS-DENOM) amount-after-fee))
    )
      (if (is-eq denominator u0)
        ERR-MATH-OVERFLOW
        (ok (/ numerator denominator))
      )
    )
  )
)

;; Integer square root via Babylonian iterations (unrolled, 8 steps)
(define-private (sqrt-u (n uint))
  (if (is-eq n u0)
    u0
    (let (
      (x0 n)
      (x1 (/ (+ x0 (/ n x0)) u2))
      (x2 (/ (+ x1 (/ n x1)) u2))
      (x3 (/ (+ x2 (/ n x2)) u2))
      (x4 (/ (+ x3 (/ n x3)) u2))
      (x5 (/ (+ x4 (/ n x4)) u2))
      (x6 (/ (+ x5 (/ n x5)) u2))
      (x7 (/ (+ x6 (/ n x6)) u2))
      (x8 (/ (+ x7 (/ n x7)) u2))
    )
      (if (<= x8 x7) x8 x7)
    )
  )
)

;; Minimum of two uint values
(define-private (min-u (a uint) (b uint))
  (if (<= a b) a b)
)

;; Update the global reward-per-token accumulator based on elapsed blocks
(define-private (update-reward-accumulator)
  (let (
    (supply     (ft-get-supply sySTX))
    (last-block (var-get last-reward-block))
    (rate       (var-get reward-rate))
  )
    (if (or (is-eq supply u0) (is-eq rate u0))
      (var-set last-reward-block stacks-block-height)
      (let (
        (blocks-elapsed
          (if (> stacks-block-height last-block)
            (- stacks-block-height last-block)
            u0
          )
        )
        (new-rewards  (* blocks-elapsed rate))
        (rpt-delta    (/ (* new-rewards PRECISION) supply))
      )
        (var-set reward-per-token-stored (+ (var-get reward-per-token-stored) rpt-delta))
        (var-set last-reward-block stacks-block-height)
      )
    )
  )
)

;; Snapshot a user's earned rewards before their sySTX balance changes
(define-private (snapshot-user-rewards (user principal))
  (let (
    (pending     (get-pending-rewards user))
    (current-rpt (var-get reward-per-token-stored))
  )
    (map-set user-reward-snapshots
      { user: user }
      {
        reward-per-token-paid: current-rpt,
        pending-rewards:       pending
      }
    )
  )
)

;; Compute protocol fee portion of an amount
(define-private (compute-protocol-fee (amount uint))
  (/ (* amount PROTOCOL-FEE-BPS) BPS-DENOM)
)

;; Compute LP fee portion of an amount
(define-private (compute-lp-fee (amount uint))
  (/ (* amount LP-FEE-BPS) BPS-DENOM)
)

;; Recompute exchange rate: rate = total-stx-backing * PRECISION / systx-supply
(define-private (update-exchange-rate)
  (let (
    (systx-supply (ft-get-supply sySTX))
    (stx-backing  (var-get total-stx-deposited))
  )
    (if (is-eq systx-supply u0)
      (var-set current-exchange-rate PRECISION)
      (var-set current-exchange-rate
        (/ (* stx-backing PRECISION) systx-supply)
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: Deposit STX -> Mint sySTX
;; ---------------------------------------------------------------------------

(define-public (deposit (stx-amount uint) (lock-blocks uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> stx-amount u0)              ERR-ZERO-AMOUNT)
    (asserts! (>= stx-amount MIN-DEPOSIT)    ERR-BELOW-MIN-DEPOSIT)

    (let (
      (caller   tx-sender)
      (existing (default-to
        { stx-deposited: u0, systx-minted: u0, deposit-block: u0,
          lock-until-block: u0, reward-debt: u0 }
        (map-get? user-deposits { user: caller })
      ))
      (new-total (+ (get stx-deposited existing) stx-amount))
    )
      (asserts! (<= new-total MAX-DEPOSIT) ERR-OVER-MAX-DEPOSIT)

      ;; Update accumulators before mutating balances
      (update-reward-accumulator)
      (snapshot-user-rewards caller)

      (let (
        (systx-to-mint (quote-deposit stx-amount))
        (lock-until    (+ stacks-block-height lock-blocks))
        (fee           (compute-protocol-fee stx-amount))
        (net-stx       (- stx-amount fee))
      )
        (asserts! (> systx-to-mint u0) ERR-ZERO-AMOUNT)

        ;; Pull STX from depositor
        (try! (stx-transfer? stx-amount caller (as-contract tx-sender)))

        ;; Accrue protocol fee
        (var-set protocol-fee-accrued (+ (var-get protocol-fee-accrued) fee))

        ;; Mint sySTX to depositor
        (try! (ft-mint? sySTX systx-to-mint caller))

        ;; Update global accounting
        (var-set total-stx-deposited (+ (var-get total-stx-deposited) net-stx))
        (var-set total-systx-supply  (+ (var-get total-systx-supply)  systx-to-mint))

        ;; Persist user record
        (map-set user-deposits { user: caller }
          {
            stx-deposited:    new-total,
            systx-minted:     (+ (get systx-minted existing) systx-to-mint),
            deposit-block:    stacks-block-height,
            lock-until-block: (if (> lock-until (get lock-until-block existing))
                                lock-until
                                (get lock-until-block existing)
                              ),
            reward-debt:      (var-get reward-per-token-stored)
          }
        )

        (update-exchange-rate)
        (ok systx-to-mint)
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: Burn sySTX -> Withdraw STX
;; ---------------------------------------------------------------------------

(define-public (withdraw (systx-amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> systx-amount u0)             ERR-ZERO-AMOUNT)

    (let (
      (caller       tx-sender)
      (user-balance (ft-get-balance sySTX caller))
      (record       (unwrap! (map-get? user-deposits { user: caller }) ERR-INSUFFICIENT-BALANCE))
    )
      (asserts! (>= user-balance systx-amount)                        ERR-INSUFFICIENT-BALANCE)
      (asserts! (>= stacks-block-height (get lock-until-block record)) ERR-LOCK-PERIOD-ACTIVE)

      ;; Snapshot before burn
      (update-reward-accumulator)
      (snapshot-user-rewards caller)

      (let (
        (stx-to-return (quote-withdraw systx-amount))
        (fee           (compute-protocol-fee stx-to-return))
        (net-stx       (- stx-to-return fee))
      )
        (asserts! (>= (var-get total-stx-deposited) net-stx) ERR-INSUFFICIENT-LIQUIDITY)

        ;; Burn sySTX
        (try! (ft-burn? sySTX systx-amount caller))

        ;; Return net STX
        (try! (as-contract (stx-transfer? net-stx tx-sender caller)))

        ;; Accrue protocol fee
        (var-set protocol-fee-accrued (+ (var-get protocol-fee-accrued) fee))

        ;; Update global accounting
        (var-set total-stx-deposited
          (if (>= (var-get total-stx-deposited) stx-to-return)
            (- (var-get total-stx-deposited) stx-to-return)
            u0
          )
        )
        (var-set total-systx-supply
          (if (>= (var-get total-systx-supply) systx-amount)
            (- (var-get total-systx-supply) systx-amount)
            u0
          )
        )

        ;; Update user record
        (map-set user-deposits { user: caller }
          (merge record
            {
              systx-minted: (if (>= (get systx-minted record) systx-amount)
                              (- (get systx-minted record) systx-amount)
                              u0
                            ),
              stx-deposited: (if (>= (get stx-deposited record) stx-to-return)
                               (- (get stx-deposited record) stx-to-return)
                               u0
                             ),
              reward-debt:  (var-get reward-per-token-stored)
            }
          )
        )

        (update-exchange-rate)
        (ok net-stx)
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: Claim Accumulated Yield Rewards
;; ---------------------------------------------------------------------------

(define-public (claim-rewards)
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)

    (let (
      (caller tx-sender)
    )
      (update-reward-accumulator)

      (let (
        (pending (get-pending-rewards caller))
      )
        (asserts! (> pending u0)                              ERR-NO-REWARDS)
        (asserts! (>= (var-get total-stx-deposited) pending)  ERR-INSUFFICIENT-LIQUIDITY)

        ;; Zero out pending before transfer (reentrancy guard)
        (map-set user-reward-snapshots { user: caller }
          {
            reward-per-token-paid: (var-get reward-per-token-stored),
            pending-rewards:       u0
          }
        )

        ;; Transfer rewards
        (try! (as-contract (stx-transfer? pending tx-sender caller)))

        (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) pending))
        (var-set total-stx-deposited
          (if (>= (var-get total-stx-deposited) pending)
            (- (var-get total-stx-deposited) pending)
            u0
          )
        )

        (update-exchange-rate)
        (ok pending)
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: AMM - Initialize Pool
;; ---------------------------------------------------------------------------

(define-public (initialize-pool (stx-amount uint) (systx-amount uint))
  (begin
    (asserts! (not (var-get contract-paused))  ERR-PAUSED)
    (asserts! (not (var-get pool-initialized)) ERR-POOL-EXISTS)
    (asserts! (> stx-amount u0)                ERR-ZERO-AMOUNT)
    (asserts! (> systx-amount u0)              ERR-ZERO-AMOUNT)

    (let (
      (caller    tx-sender)
      (lp-tokens (sqrt-u (* stx-amount systx-amount)))
    )
      (asserts! (> lp-tokens u0) ERR-ZERO-AMOUNT)

      ;; Deposit both assets
      (try! (stx-transfer? stx-amount caller (as-contract tx-sender)))
      (try! (ft-transfer? sySTX systx-amount caller (as-contract tx-sender)))

      ;; Issue LP tokens to the initializer
      (try! (ft-mint? sySTX-LP lp-tokens caller))

      ;; Set pool state
      (var-set pool-stx-reserve     stx-amount)
      (var-set pool-systx-reserve   systx-amount)
      (var-set pool-lp-total-supply lp-tokens)
      (var-set pool-k               (* stx-amount systx-amount))
      (var-set pool-initialized     true)

      ;; Record LP position
      (map-set lp-positions { provider: caller }
        {
          lp-tokens:      lp-tokens,
          stx-provided:   stx-amount,
          systx-provided: systx-amount,
          entry-block:    stacks-block-height
        }
      )

      (ok lp-tokens)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: AMM - Add Liquidity
;; ---------------------------------------------------------------------------

(define-public (add-liquidity (stx-amount uint) (systx-max uint) (min-lp-tokens uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (var-get pool-initialized)      ERR-INVALID-POOL)
    (asserts! (> stx-amount u0)               ERR-ZERO-AMOUNT)

    (let (
      (caller        tx-sender)
      (stx-reserve   (var-get pool-stx-reserve))
      (systx-reserve (var-get pool-systx-reserve))
      (lp-supply     (var-get pool-lp-total-supply))
      ;; Maintain ratio: systx-required = stx-amount * systx-reserve / stx-reserve
      (systx-required (/ (* stx-amount systx-reserve) stx-reserve))
      ;; LP tokens proportional to STX share
      (lp-tokens      (/ (* stx-amount lp-supply) stx-reserve))
    )
      (asserts! (<= systx-required systx-max) ERR-SLIPPAGE-TOO-HIGH)
      (asserts! (>= lp-tokens min-lp-tokens)  ERR-SLIPPAGE-TOO-HIGH)
      (asserts! (> lp-tokens u0)              ERR-ZERO-AMOUNT)

      ;; Transfer assets into pool
      (try! (stx-transfer? stx-amount caller (as-contract tx-sender)))
      (try! (ft-transfer? sySTX systx-required caller (as-contract tx-sender)))

      ;; Mint LP tokens
      (try! (ft-mint? sySTX-LP lp-tokens caller))

      ;; Update reserves
      (var-set pool-stx-reserve    (+ stx-reserve   stx-amount))
      (var-set pool-systx-reserve  (+ systx-reserve systx-required))
      (var-set pool-lp-total-supply (+ lp-supply    lp-tokens))
      (var-set pool-k
        (* (+ stx-reserve stx-amount) (+ systx-reserve systx-required))
      )

      ;; Merge into LP position
      (let (
        (existing (default-to
          { lp-tokens: u0, stx-provided: u0, systx-provided: u0, entry-block: u0 }
          (map-get? lp-positions { provider: caller })
        ))
      )
        (map-set lp-positions { provider: caller }
          {
            lp-tokens:      (+ (get lp-tokens existing)      lp-tokens),
            stx-provided:   (+ (get stx-provided existing)   stx-amount),
            systx-provided: (+ (get systx-provided existing) systx-required),
            entry-block:    stacks-block-height
          }
        )
      )

      (ok lp-tokens)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: AMM - Remove Liquidity
;; ---------------------------------------------------------------------------

(define-public (remove-liquidity (lp-amount uint) (min-stx uint) (min-systx uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (var-get pool-initialized)      ERR-INVALID-POOL)
    (asserts! (> lp-amount u0)                ERR-ZERO-AMOUNT)

    (let (
      (caller        tx-sender)
      (lp-supply     (var-get pool-lp-total-supply))
      (stx-reserve   (var-get pool-stx-reserve))
      (systx-reserve (var-get pool-systx-reserve))
      (lp-balance    (ft-get-balance sySTX-LP caller))
    )
      (asserts! (>= lp-balance lp-amount) ERR-INSUFFICIENT-BALANCE)
      (asserts! (> lp-supply u0)          ERR-INSUFFICIENT-LIQUIDITY)

      (let (
        (stx-out   (/ (* lp-amount stx-reserve)   lp-supply))
        (systx-out (/ (* lp-amount systx-reserve) lp-supply))
      )
        (asserts! (>= stx-out   min-stx)   ERR-SLIPPAGE-TOO-HIGH)
        (asserts! (>= systx-out min-systx) ERR-SLIPPAGE-TOO-HIGH)

        ;; Burn LP tokens
        (try! (ft-burn? sySTX-LP lp-amount caller))

        ;; Return assets
        (try! (as-contract (stx-transfer? stx-out tx-sender caller)))
        (try! (as-contract (ft-transfer? sySTX systx-out tx-sender caller)))

        ;; Update reserves
        (var-set pool-stx-reserve
          (if (>= stx-reserve stx-out) (- stx-reserve stx-out) u0)
        )
        (var-set pool-systx-reserve
          (if (>= systx-reserve systx-out) (- systx-reserve systx-out) u0)
        )
        (var-set pool-lp-total-supply
          (if (>= lp-supply lp-amount) (- lp-supply lp-amount) u0)
        )
        (var-set pool-k
          (* (var-get pool-stx-reserve) (var-get pool-systx-reserve))
        )

        ;; Update LP position record
        (let (
          (existing (default-to
            { lp-tokens: u0, stx-provided: u0, systx-provided: u0, entry-block: u0 }
            (map-get? lp-positions { provider: caller })
          ))
        )
          (map-set lp-positions { provider: caller }
            (merge existing
              {
                lp-tokens: (if (>= (get lp-tokens existing) lp-amount)
                             (- (get lp-tokens existing) lp-amount)
                             u0
                           )
              }
            )
          )
        )

        (ok { stx-out: stx-out, systx-out: systx-out })
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: AMM - Swap STX for sySTX
;; ---------------------------------------------------------------------------

(define-public (swap-stx-for-systx (stx-in uint) (min-systx-out uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (var-get pool-initialized)      ERR-INVALID-POOL)
    (asserts! (> stx-in u0)                   ERR-ZERO-AMOUNT)

    (let (
      (caller        tx-sender)
      (stx-reserve   (var-get pool-stx-reserve))
      (systx-reserve (var-get pool-systx-reserve))
    )
      (let (
        (systx-out (try! (amm-get-output stx-in stx-reserve systx-reserve)))
      )
        (asserts! (>= systx-out min-systx-out) ERR-SLIPPAGE-TOO-HIGH)
        (asserts! (> systx-out u0)             ERR-INSUFFICIENT-LIQUIDITY)

        ;; Transfer STX in
        (try! (stx-transfer? stx-in caller (as-contract tx-sender)))

        ;; Transfer sySTX out
        (try! (as-contract (ft-transfer? sySTX systx-out tx-sender caller)))

        ;; Update reserves (LP fee stays in pool)
        (var-set pool-stx-reserve    (+ stx-reserve stx-in))
        (var-set pool-systx-reserve
          (if (>= systx-reserve systx-out) (- systx-reserve systx-out) u0)
        )
        (var-set pool-k (* (var-get pool-stx-reserve) (var-get pool-systx-reserve)))

        (ok systx-out)
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: AMM - Swap sySTX for STX
;; ---------------------------------------------------------------------------

(define-public (swap-systx-for-stx (systx-in uint) (min-stx-out uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (var-get pool-initialized)      ERR-INVALID-POOL)
    (asserts! (> systx-in u0)                 ERR-ZERO-AMOUNT)

    (let (
      (caller        tx-sender)
      (stx-reserve   (var-get pool-stx-reserve))
      (systx-reserve (var-get pool-systx-reserve))
    )
      (let (
        (stx-out (try! (amm-get-output systx-in systx-reserve stx-reserve)))
      )
        (asserts! (>= stx-out min-stx-out) ERR-SLIPPAGE-TOO-HIGH)
        (asserts! (> stx-out u0)           ERR-INSUFFICIENT-LIQUIDITY)

        ;; Transfer sySTX in
        (try! (ft-transfer? sySTX systx-in caller (as-contract tx-sender)))

        ;; Transfer STX out
        (try! (as-contract (stx-transfer? stx-out tx-sender caller)))

        ;; Update reserves
        (var-set pool-systx-reserve  (+ systx-reserve systx-in))
        (var-set pool-stx-reserve
          (if (>= stx-reserve stx-out) (- stx-reserve stx-out) u0)
        )
        (var-set pool-k (* (var-get pool-stx-reserve) (var-get pool-systx-reserve)))

        (ok stx-out)
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: Epoch Management - Advance Epoch
;; ---------------------------------------------------------------------------

(define-public (advance-epoch)
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)

    (let (
      (epoch-start (var-get epoch-start-block))
      (cur-epoch   (var-get current-epoch))
    )
      (asserts! (>= stacks-block-height (+ epoch-start EPOCH-LENGTH)) ERR-EPOCH-NOT-ENDED)

      ;; Finalize current epoch record
      (match (map-get? epoch-rewards { epoch: cur-epoch })
        existing
          (map-set epoch-rewards { epoch: cur-epoch }
            (merge existing { finalized: true, end-block: stacks-block-height })
          )
        true
      )

      ;; Open the next epoch
      (let (
        (next-epoch (+ cur-epoch u1))
      )
        (var-set current-epoch       next-epoch)
        (var-set epoch-start-block   stacks-block-height)
        (var-set reward-rate         u0)

        (map-set epoch-rewards { epoch: next-epoch }
          {
            total-rewards:    u0,
            reward-per-token: (var-get reward-per-token-stored),
            start-block:      stacks-block-height,
            end-block:        u0,
            finalized:        false
          }
        )

        (ok next-epoch)
      )
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: Operator - Inject Stacking Rewards
;; ---------------------------------------------------------------------------

(define-public (inject-rewards (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> amount u0)                   ERR-ZERO-AMOUNT)
    (asserts!
      (or
        (is-eq tx-sender CONTRACT-OWNER)
        (default-to false
          (get approved (map-get? approved-operators { operator: tx-sender }))
        )
      )
      ERR-NOT-AUTHORIZED
    )

    ;; Flush accumulator before adjusting rate
    (update-reward-accumulator)

    (let (
      (systx-supply (ft-get-supply sySTX))
      (blocks-remaining
        (let (
          (epoch-end (+ (var-get epoch-start-block) EPOCH-LENGTH))
        )
          (if (> epoch-end stacks-block-height)
            (- epoch-end stacks-block-height)
            u1
          )
        )
      )
    )
      ;; Pull rewards into the contract
      (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

      ;; Grow the STX backing pool
      (var-set total-stx-deposited (+ (var-get total-stx-deposited) amount))

      ;; Set reward emission rate for remaining epoch blocks
      (if (> systx-supply u0)
        (var-set reward-rate (/ (* amount PRECISION) blocks-remaining))
        false
      )

      ;; Update epoch record
      (let (
        (cur-epoch (var-get current-epoch))
      )
        (match (map-get? epoch-rewards { epoch: cur-epoch })
          existing
            (map-set epoch-rewards { epoch: cur-epoch }
              (merge existing
                { total-rewards: (+ (get total-rewards existing) amount) }
              )
            )
          (map-set epoch-rewards { epoch: cur-epoch }
            {
              total-rewards:    amount,
              reward-per-token: (var-get reward-per-token-stored),
              start-block:      (var-get epoch-start-block),
              end-block:        u0,
              finalized:        false
            }
          )
        )
      )

      (update-exchange-rate)
      (ok amount)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Public: SIP-010 Transfer
;; ---------------------------------------------------------------------------

(define-public (transfer
    (amount    uint)
    (sender    principal)
    (recipient principal)
    (memo      (optional (buff 34)))
  )
  (begin
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0)            ERR-ZERO-AMOUNT)

    ;; Keep reward snapshots consistent across balance changes
    (update-reward-accumulator)
    (snapshot-user-rewards sender)
    (snapshot-user-rewards recipient)

    (try! (ft-transfer? sySTX amount sender recipient))
    (match memo m (begin (print m) true) true)
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Admin: Governance Functions
;; ---------------------------------------------------------------------------

(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused paused)
    (ok paused)
  )
)

(define-public (set-treasury (new-treasury principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set treasury new-treasury)
    (ok new-treasury)
  )
)

(define-public (set-operator (operator principal) (approved bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set approved-operators { operator: operator } { approved: approved })
    (ok approved)
  )
)

;; Sweep accrued protocol fees to the treasury address
(define-public (collect-fees)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (let (
      (fees      (var-get protocol-fee-accrued))
      (recipient (var-get treasury))
    )
      (asserts! (> fees u0) ERR-NO-REWARDS)
      (var-set protocol-fee-accrued u0)
      (try! (as-contract (stx-transfer? fees tx-sender recipient)))
      (ok fees)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Contract Initialization
;; ---------------------------------------------------------------------------

(begin
  ;; Seed epoch 0 record
  (map-set epoch-rewards { epoch: u0 }
    {
      total-rewards:    u0,
      reward-per-token: u0,
      start-block:      stacks-block-height,
      end-block:        u0,
      finalized:        false
    }
  )
  (var-set last-reward-block stacks-block-height)
)
