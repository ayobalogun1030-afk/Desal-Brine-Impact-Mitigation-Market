;; Market Clearing Contract
;; Price per impact unit avoided with compliance attestation

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-authorized (err u301))
(define-constant err-insufficient-credits (err u302))
(define-constant err-listing-not-found (err u303))
(define-constant err-order-not-found (err u304))
(define-constant err-insufficient-payment (err u305))
(define-constant err-already-filled (err u306))
(define-constant err-self-trade (err u307))
(define-constant err-invalid-quantity (err u308))
(define-constant err-market-paused (err u309))

;; Market parameters
(define-constant min-credit-price u1000) ;; Minimum price in microSTX
(define-constant max-credit-price u1000000) ;; Maximum price in microSTX
(define-constant market-fee-percentage u2) ;; 2% market fee

;; Data Variables
(define-data-var listing-id-nonce uint u0)
(define-data-var order-id-nonce uint u0)
(define-data-var transaction-id-nonce uint u0)
(define-data-var market-paused bool false)
(define-data-var total-volume uint u0)
(define-data-var total-fees-collected uint u0)

;; Data Maps

;; Impact Credit Balances
(define-map credit-balances
    { holder: principal }
    { balance: uint, last-updated: uint }
)

;; Credit Listings (Sell Orders)
(define-map listings
    { listing-id: uint }
    {
        seller: principal,
        quantity: uint,
        price-per-unit: uint,
        remaining-quantity: uint,
        created-at: uint,
        expires-at: uint,
        status: (string-ascii 20)
    }
)

;; Purchase Orders (Buy Orders)
(define-map orders
    { order-id: uint }
    {
        buyer: principal,
        quantity: uint,
        max-price-per-unit: uint,
        filled-quantity: uint,
        created-at: uint,
        expires-at: uint,
        status: (string-ascii 20)
    }
)

;; Transaction History
(define-map transactions
    { transaction-id: uint }
    {
        seller: principal,
        buyer: principal,
        quantity: uint,
        price-per-unit: uint,
        total-amount: uint,
        fee-amount: uint,
        timestamp: uint,
        listing-id: uint,
        order-id: uint
    }
)

;; Compliance Attestations
(define-map attestations
    { facility: principal, period: uint }
    {
        credits-retired: uint,
        impact-avoided: uint,
        attestation-date: uint,
        attested-by: principal,
        verified: bool
    }
)

;; Market Statistics
(define-map price-history
    { period: uint }
    {
        avg-price: uint,
        high-price: uint,
        low-price: uint,
        volume: uint,
        trade-count: uint
    }
)

;; Authorized Participants
(define-map authorized-traders
    { trader: principal }
    { authorized: bool, tier: uint }
)

;; Public Functions

;; Mint credits (only contract owner or authorized minter)
(define-public (mint-credits (recipient principal) (amount uint))
    (let
        (
            (current-balance (default-to { balance: u0, last-updated: u0 } 
                (map-get? credit-balances { holder: recipient })))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> amount u0) err-invalid-quantity)
        
        (map-set credit-balances
            { holder: recipient }
            { 
                balance: (+ (get balance current-balance) amount),
                last-updated: stacks-block-height
            }
        )
        (ok amount)
    )
)

;; Create a sell listing
(define-public (create-listing (quantity uint) (price-per-unit uint) (validity-blocks uint))
    (let
        (
            (new-listing-id (+ (var-get listing-id-nonce) u1))
            (seller-balance (get-balance tx-sender))
        )
        (asserts! (not (var-get market-paused)) err-market-paused)
        (asserts! (>= seller-balance quantity) err-insufficient-credits)
        (asserts! (>= price-per-unit min-credit-price) err-invalid-quantity)
        (asserts! (<= price-per-unit max-credit-price) err-invalid-quantity)
        (asserts! (> quantity u0) err-invalid-quantity)
        
        ;; Escrow credits
        (try! (transfer-credits tx-sender (as-contract tx-sender) quantity))
        
        (map-set listings
            { listing-id: new-listing-id }
            {
                seller: tx-sender,
                quantity: quantity,
                price-per-unit: price-per-unit,
                remaining-quantity: quantity,
                created-at: stacks-block-height,
                expires-at: (+ stacks-block-height validity-blocks),
                status: "active"
            }
        )
        (var-set listing-id-nonce new-listing-id)
        (ok new-listing-id)
    )
)

;; Create a buy order
(define-public (create-order (quantity uint) (max-price-per-unit uint) (validity-blocks uint))
    (let
        (
            (new-order-id (+ (var-get order-id-nonce) u1))
        )
        (asserts! (not (var-get market-paused)) err-market-paused)
        (asserts! (>= max-price-per-unit min-credit-price) err-invalid-quantity)
        (asserts! (> quantity u0) err-invalid-quantity)
        
        (map-set orders
            { order-id: new-order-id }
            {
                buyer: tx-sender,
                quantity: quantity,
                max-price-per-unit: max-price-per-unit,
                filled-quantity: u0,
                created-at: stacks-block-height,
                expires-at: (+ stacks-block-height validity-blocks),
                status: "active"
            }
        )
        (var-set order-id-nonce new-order-id)
        (ok new-order-id)
    )
)

;; Execute a trade (buy from listing)
(define-public (buy-credits (listing-id uint) (quantity uint))
    (let
        (
            (listing (unwrap! (map-get? listings { listing-id: listing-id }) err-listing-not-found))
            (price-per-unit (get price-per-unit listing))
            (total-cost (* quantity price-per-unit))
            (fee-amount (/ (* total-cost market-fee-percentage) u100))
            (seller-amount (- total-cost fee-amount))
            (new-tx-id (+ (var-get transaction-id-nonce) u1))
        )
        (asserts! (not (var-get market-paused)) err-market-paused)
        (asserts! (is-eq (get status listing) "active") err-already-filled)
        (asserts! (not (is-eq tx-sender (get seller listing))) err-self-trade)
        (asserts! (<= quantity (get remaining-quantity listing)) err-insufficient-credits)
        (asserts! (> quantity u0) err-invalid-quantity)
        
        ;; Transfer credits from escrow to buyer
        (try! (as-contract (transfer-credits tx-sender (get seller listing) u0)))
        (try! (transfer-credits (as-contract tx-sender) tx-sender quantity))
        
        ;; Update listing
        (map-set listings
            { listing-id: listing-id }
            (merge listing {
                remaining-quantity: (- (get remaining-quantity listing) quantity),
                status: (if (is-eq (- (get remaining-quantity listing) quantity) u0) "filled" "active")
            })
        )
        
        ;; Record transaction
        (map-set transactions
            { transaction-id: new-tx-id }
            {
                seller: (get seller listing),
                buyer: tx-sender,
                quantity: quantity,
                price-per-unit: price-per-unit,
                total-amount: total-cost,
                fee-amount: fee-amount,
                timestamp: stacks-block-height,
                listing-id: listing-id,
                order-id: u0
            }
        )
        
        ;; Update market statistics
        (var-set transaction-id-nonce new-tx-id)
        (var-set total-volume (+ (var-get total-volume) quantity))
        (var-set total-fees-collected (+ (var-get total-fees-collected) fee-amount))
        
        (ok new-tx-id)
    )
)

;; Cancel a listing
(define-public (cancel-listing (listing-id uint))
    (let
        (
            (listing (unwrap! (map-get? listings { listing-id: listing-id }) err-listing-not-found))
        )
        (asserts! (is-eq tx-sender (get seller listing)) err-not-authorized)
        (asserts! (is-eq (get status listing) "active") err-already-filled)
        
        ;; Return escrowed credits
        (try! (as-contract (transfer-credits tx-sender (get seller listing) (get remaining-quantity listing))))
        
        (map-set listings
            { listing-id: listing-id }
            (merge listing { status: "cancelled", remaining-quantity: u0 })
        )
        (ok true)
    )
)

;; Retire credits for compliance
(define-public (retire-credits (quantity uint) (period uint))
    (let
        (
            (impact-avoided (* quantity u100))
        )
        (asserts! (>= (get-balance tx-sender) quantity) err-insufficient-credits)
        (try! (transfer-credits tx-sender (as-contract tx-sender) quantity))
        
        (map-set attestations
            { facility: tx-sender, period: period }
            {
                credits-retired: quantity,
                impact-avoided: impact-avoided,
                attestation-date: stacks-block-height,
                attested-by: tx-sender,
                verified: false
            }
        )
        (ok quantity)
    )
)

;; Verify compliance attestation (admin only)
(define-public (verify-attestation (facility principal) (period uint))
    (let
        (
            (attestation (unwrap! (map-get? attestations { facility: facility, period: period }) err-listing-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set attestations
            { facility: facility, period: period }
            (merge attestation { verified: true })
        )
        (ok true)
    )
)

;; Admin Functions

;; Pause/unpause market
(define-public (set-market-paused (paused bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set market-paused paused)
        (ok true)
    )
)

;; Authorize trader
(define-public (authorize-trader (trader principal) (tier uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-traders
            { trader: trader }
            { authorized: true, tier: tier }
        )
        (ok true)
    )
)

;; Read-only Functions

;; Get credit balance
(define-read-only (get-balance (holder principal))
    (default-to u0 (get balance (map-get? credit-balances { holder: holder })))
)

;; Get listing details
(define-read-only (get-listing (listing-id uint))
    (map-get? listings { listing-id: listing-id })
)

;; Get order details
(define-read-only (get-order (order-id uint))
    (map-get? orders { order-id: order-id })
)

;; Get transaction details
(define-read-only (get-transaction (transaction-id uint))
    (map-get? transactions { transaction-id: transaction-id })
)

;; Get attestation
(define-read-only (get-attestation (facility principal) (period uint))
    (map-get? attestations { facility: facility, period: period })
)

;; Get market statistics
(define-read-only (get-market-stats)
    (ok {
        total-volume: (var-get total-volume),
        total-fees: (var-get total-fees-collected),
        listing-count: (var-get listing-id-nonce),
        order-count: (var-get order-id-nonce),
        transaction-count: (var-get transaction-id-nonce),
        paused: (var-get market-paused)
    })
)

;; Check if trader is authorized
(define-read-only (is-authorized-trader (trader principal))
    (default-to false (get authorized (map-get? authorized-traders { trader: trader })))
)

;; Get price history for period
(define-read-only (get-price-history (period uint))
    (map-get? price-history { period: period })
)

;; Private Functions

;; Transfer credits between accounts
(define-private (transfer-credits (sender principal) (recipient principal) (amount uint))
    (let
        (
            (sender-balance (default-to { balance: u0, last-updated: u0 } 
                (map-get? credit-balances { holder: sender })))
            (recipient-balance (default-to { balance: u0, last-updated: u0 } 
                (map-get? credit-balances { holder: recipient })))
        )
        (asserts! (>= (get balance sender-balance) amount) err-insufficient-credits)
        
        (map-set credit-balances
            { holder: sender }
            { balance: (- (get balance sender-balance) amount), last-updated: stacks-block-height }
        )
        (map-set credit-balances
            { holder: recipient }
            { balance: (+ (get balance recipient-balance) amount), last-updated: stacks-block-height }
        )
        (ok true)
    )
)

;; Calculate market fee
(define-private (calculate-fee (amount uint))
    (/ (* amount market-fee-percentage) u100)
)

;; Check if listing is expired
(define-private (is-listing-expired (listing-id uint))
    (match (map-get? listings { listing-id: listing-id })
        listing (> stacks-block-height (get expires-at listing))
        true
    )
)

;; Calculate average price
(define-private (calculate-average-price (total-amount uint) (quantity uint))
    (if (> quantity u0)
        (/ total-amount quantity)
        u0
    )
)

