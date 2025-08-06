;; Cross-Border Payment System Smart Contract
;; Allows secure international transfers with multi-currency support

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-payment-not-found (err u104))
(define-constant err-payment-already-completed (err u105))
(define-constant err-payment-expired (err u106))
(define-constant err-invalid-recipient (err u107))
(define-constant err-currency-not-supported (err u108))

;; Data Variables
(define-data-var payment-counter uint u0)
(define-data-var fee-percentage uint u250) ;; 2.5% = 250 basis points
(define-data-var contract-paused bool false)
(define-data-var global-nonce uint u0) ;; Simple nonce for uniqueness

;; Supported currencies (currency-id -> enabled)
(define-map supported-currencies 
  { currency: (string-ascii 8) }
  { 
    enabled: bool,
    exchange-rate: uint, ;; Rate to STX (multiplied by 1000000 for precision)
    min-amount: uint,
    max-amount: uint
  })

;; User balances per currency
(define-map user-balances 
  { user: principal, currency: (string-ascii 8) }
  { balance: uint })

;; Payment records
(define-map payments
  { payment-id: uint }
  {
    sender: principal,
    recipient: principal,
    amount: uint,
    currency: (string-ascii 8),
    fee: uint,
    status: (string-ascii 20), ;; "pending", "completed", "cancelled"
    nonce: uint, ;; Simple ordering/uniqueness
    completed-nonce: (optional uint),
    reference: (string-ascii 64)
  })

;; Payment expiry tracking (simplified - payments expire after 1000 operations)
(define-map payment-expiry
  { payment-id: uint }
  { expiry-nonce: uint })

;; Exchange rate oracles (authorized addresses that can update rates)
(define-map authorized-oracles principal bool)

;; Initialize supported currencies
(map-set supported-currencies 
  { currency: "USD" }
  { enabled: true, exchange-rate: u2000000, min-amount: u100, max-amount: u100000000 })

(map-set supported-currencies 
  { currency: "EUR" }
  { enabled: true, exchange-rate: u1800000, min-amount: u100, max-amount: u100000000 })

(map-set supported-currencies 
  { currency: "GBP" }
  { enabled: true, exchange-rate: u1500000, min-amount: u100, max-amount: u100000000 })

(map-set supported-currencies 
  { currency: "STX" }
  { enabled: true, exchange-rate: u1000000, min-amount: u1, max-amount: u1000000000 })

;; Helper function to increment nonce
(define-private (increment-nonce)
  (begin
    (var-set global-nonce (+ (var-get global-nonce) u1))
    (var-get global-nonce)))

;; Admin Functions

;; Add or update supported currency
(define-public (add-currency (currency (string-ascii 8)) (exchange-rate uint) (min-amount uint) (max-amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (increment-nonce)
    (ok (map-set supported-currencies
      { currency: currency }
      { enabled: true, exchange-rate: exchange-rate, min-amount: min-amount, max-amount: max-amount }))))

;; Disable currency
(define-public (disable-currency (currency (string-ascii 8)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (increment-nonce)
    (match (map-get? supported-currencies { currency: currency })
      currency-data (ok (map-set supported-currencies
        { currency: currency }
        (merge currency-data { enabled: false })))
      err-currency-not-supported)))

;; Update exchange rate (only authorized oracles)
(define-public (update-exchange-rate (currency (string-ascii 8)) (new-rate uint))
  (begin
    (asserts! (default-to false (map-get? authorized-oracles tx-sender)) err-not-authorized)
    (increment-nonce)
    (match (map-get? supported-currencies { currency: currency })
      currency-data (ok (map-set supported-currencies
        { currency: currency }
        (merge currency-data { exchange-rate: new-rate })))
      err-currency-not-supported)))

;; Add authorized oracle
(define-public (add-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (increment-nonce)
    (ok (map-set authorized-oracles oracle true))))

;; Set fee percentage
(define-public (set-fee-percentage (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (increment-nonce)
    (ok (var-set fee-percentage new-fee))))

;; Pause/unpause contract
(define-public (toggle-pause)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (increment-nonce)
    (ok (var-set contract-paused (not (var-get contract-paused))))))

;; User Functions

;; Deposit funds
(define-public (deposit (currency (string-ascii 8)) (amount uint))
  (let
    (
      (current-balance (default-to u0 (get balance (map-get? user-balances { user: tx-sender, currency: currency }))))
      (currency-info (unwrap! (map-get? supported-currencies { currency: currency }) err-currency-not-supported))
    )
    (begin
      (asserts! (not (var-get contract-paused)) err-not-authorized)
      (asserts! (get enabled currency-info) err-currency-not-supported)
      (asserts! (> amount u0) err-invalid-amount)
      (increment-nonce)
      
      ;; For STX deposits, transfer from user to contract
      (if (is-eq currency "STX")
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        true)
      
      (ok (map-set user-balances 
        { user: tx-sender, currency: currency }
        { balance: (+ current-balance amount) })))))

;; Withdraw funds
(define-public (withdraw (currency (string-ascii 8)) (amount uint))
  (let
    (
      (current-balance (default-to u0 (get balance (map-get? user-balances { user: tx-sender, currency: currency }))))
    )
    (begin
      (asserts! (not (var-get contract-paused)) err-not-authorized)
      (asserts! (>= current-balance amount) err-insufficient-balance)
      (asserts! (> amount u0) err-invalid-amount)
      (increment-nonce)
      
      ;; For STX withdrawals, transfer from contract to user
      (if (is-eq currency "STX")
        (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
        true)
      
      (ok (map-set user-balances 
        { user: tx-sender, currency: currency }
        { balance: (- current-balance amount) })))))

;; Create cross-border payment
(define-public (create-payment 
  (recipient principal) 
  (amount uint) 
  (currency (string-ascii 8))
  (reference (string-ascii 64)))
  (let
    (
      (payment-id (+ (var-get payment-counter) u1))
      (sender-balance (default-to u0 (get balance (map-get? user-balances { user: tx-sender, currency: currency }))))
      (currency-info (unwrap! (map-get? supported-currencies { currency: currency }) err-currency-not-supported))
      (fee (/ (* amount (var-get fee-percentage)) u10000))
      (total-required (+ amount fee))
      (current-nonce (increment-nonce))
      (expiry-nonce (+ current-nonce u1000)) ;; Expires after 1000 more operations
    )
    (begin
      (asserts! (not (var-get contract-paused)) err-not-authorized)
      (asserts! (get enabled currency-info) err-currency-not-supported)
      (asserts! (> amount u0) err-invalid-amount)
      (asserts! (>= amount (get min-amount currency-info)) err-invalid-amount)
      (asserts! (<= amount (get max-amount currency-info)) err-invalid-amount)
      (asserts! (not (is-eq tx-sender recipient)) err-invalid-recipient)
      (asserts! (>= sender-balance total-required) err-insufficient-balance)
      
      ;; Deduct amount + fee from sender's balance
      (map-set user-balances 
        { user: tx-sender, currency: currency }
        { balance: (- sender-balance total-required) })
      
      ;; Set payment expiry
      (map-set payment-expiry
        { payment-id: payment-id }
        { expiry-nonce: expiry-nonce })
      
      ;; Create payment record
      (map-set payments
        { payment-id: payment-id }
        {
          sender: tx-sender,
          recipient: recipient,
          amount: amount,
          currency: currency,
          fee: fee,
          status: "pending",
          nonce: current-nonce,
          completed-nonce: none,
          reference: reference
        })
      
      ;; Update counter
      (var-set payment-counter payment-id)
      
      (ok payment-id))))

;; Check if payment has expired
(define-private (is-payment-expired (payment-id uint))
  (let
    (
      (expiry-info (map-get? payment-expiry { payment-id: payment-id }))
      (current-nonce (var-get global-nonce))
    )
    (match expiry-info
      expiry-data (>= current-nonce (get expiry-nonce expiry-data))
      false))) ;; If no expiry set, not expired

;; Complete payment (recipient claims)
(define-public (complete-payment (payment-id uint))
  (let
    (
      (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) err-payment-not-found))
      (completion-nonce (increment-nonce))
    )
    (begin
      (asserts! (not (var-get contract-paused)) err-not-authorized)
      (asserts! (is-eq tx-sender (get recipient payment-data)) err-not-authorized)
      (asserts! (is-eq (get status payment-data) "pending") err-payment-already-completed)
      (asserts! (not (is-payment-expired payment-id)) err-payment-expired)
      
      ;; Add amount to recipient's balance
      (let
        (
          (recipient-balance (default-to u0 (get balance (map-get? user-balances 
            { user: (get recipient payment-data), currency: (get currency payment-data) }))))
        )
        (map-set user-balances 
          { user: (get recipient payment-data), currency: (get currency payment-data) }
          { balance: (+ recipient-balance (get amount payment-data)) }))
      
      ;; Update payment status
      (map-set payments
        { payment-id: payment-id }
        (merge payment-data { 
          status: "completed",
          completed-nonce: (some completion-nonce)
        }))
      
      (ok true))))

;; Cancel payment (sender can cancel if not completed)
(define-public (cancel-payment (payment-id uint))
  (let
    (
      (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) err-payment-not-found))
    )
    (begin
      (asserts! (not (var-get contract-paused)) err-not-authorized)
      (asserts! (is-eq tx-sender (get sender payment-data)) err-not-authorized)
      (asserts! (is-eq (get status payment-data) "pending") err-payment-already-completed)
      (increment-nonce)
      
      ;; Refund amount + fee to sender
      (let
        (
          (sender-balance (default-to u0 (get balance (map-get? user-balances 
            { user: (get sender payment-data), currency: (get currency payment-data) }))))
          (refund-amount (+ (get amount payment-data) (get fee payment-data)))
        )
        (map-set user-balances 
          { user: (get sender payment-data), currency: (get currency payment-data) }
          { balance: (+ sender-balance refund-amount) }))
      
      ;; Update payment status
      (map-set payments
        { payment-id: payment-id }
        (merge payment-data { status: "cancelled" }))
      
      (ok true))))

;; Cleanup expired payments (anyone can call this)
(define-public (cleanup-expired-payment (payment-id uint))
  (let
    (
      (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) err-payment-not-found))
    )
    (begin
      (asserts! (not (var-get contract-paused)) err-not-authorized)
      (asserts! (is-eq (get status payment-data) "pending") err-payment-already-completed)
      (asserts! (is-payment-expired payment-id) err-not-authorized)
      (increment-nonce)
      
      ;; Refund amount + fee to sender
      (let
        (
          (sender-balance (default-to u0 (get balance (map-get? user-balances 
            { user: (get sender payment-data), currency: (get currency payment-data) }))))
          (refund-amount (+ (get amount payment-data) (get fee payment-data)))
        )
        (map-set user-balances 
          { user: (get sender payment-data), currency: (get currency payment-data) }
          { balance: (+ sender-balance refund-amount) }))
      
      ;; Update payment status
      (map-set payments
        { payment-id: payment-id }
        (merge payment-data { status: "expired" }))
      
      (ok true))))

;; Read-only functions

;; Get user balance
(define-read-only (get-balance (user principal) (currency (string-ascii 8)))
  (default-to u0 (get balance (map-get? user-balances { user: user, currency: currency }))))

;; Get payment details
(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id }))

;; Get currency info
(define-read-only (get-currency-info (currency (string-ascii 8)))
  (map-get? supported-currencies { currency: currency }))

;; Calculate fee for amount
(define-read-only (calculate-fee (amount uint))
  (/ (* amount (var-get fee-percentage)) u10000))

;; Get current fee percentage
(define-read-only (get-fee-percentage)
  (var-get fee-percentage))

;; Get payment counter
(define-read-only (get-payment-counter)
  (var-get payment-counter))

;; Check if contract is paused
(define-read-only (is-paused)
  (var-get contract-paused))

;; Get current global nonce
(define-read-only (get-global-nonce)
  (var-get global-nonce))

;; Check if payment is expired
(define-read-only (check-payment-expired (payment-id uint))
  (is-payment-expired payment-id))

;; Convert amount between currencies
(define-read-only (convert-currency (amount uint) (from-currency (string-ascii 8)) (to-currency (string-ascii 8)))
  (let
    (
      (from-rate (get exchange-rate (unwrap! (map-get? supported-currencies { currency: from-currency }) err-currency-not-supported)))
      (to-rate (get exchange-rate (unwrap! (map-get? supported-currencies { currency: to-currency }) err-currency-not-supported)))
    )
    (ok (/ (* amount from-rate) to-rate))))