;; Student Loan Forgiveness Tracker Smart Contract
;; Manages student loan tracking, service verification, and automated forgiveness

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-invalid-dates (err u105))
(define-constant err-insufficient-balance (err u106))
(define-constant err-not-eligible (err u107))
(define-constant err-contract-paused (err u108))
(define-constant err-invalid-parameters (err u109))
(define-constant err-already-forgiven (err u110))

;; Forgiveness threshold in years (10 years of service required)
(define-data-var forgiveness-threshold-years uint u10)
(define-data-var contract-paused bool false)
(define-data-var total-borrowers uint u0)
(define-data-var total-loans-registered uint u0)
(define-data-var total-amount-forgiven uint u0)

;; Data Maps

;; Borrower information
(define-map borrowers
  principal
  {
    registered-at: uint,
    total-loans: uint,
    total-debt: uint,
    total-service-years: uint,
    forgiveness-applied: bool,
    forgiveness-amount: uint,
    active: bool
  }
)

;; Loan records - composite key (borrower, loan-id)
(define-map loans
  { borrower: principal, loan-id: uint }
  {
    original-principal: uint,
    current-balance: uint,
    interest-rate: uint,
    origination-date: uint,
    payment-count: uint,
    total-paid: uint,
    forgiveness-applied: uint,
    active: bool
  }
)

;; Service records - composite key (borrower, record-id)
(define-map service-records
  { borrower: principal, record-id: uint }
  {
    employer-name: (string-ascii 100),
    start-date: uint,
    end-date: uint,
    verified: bool,
    verifier: principal,
    service-years: uint,
    submitted-at: uint
  }
)

;; Payment history - composite key (borrower, loan-id, payment-id)
(define-map payment-history
  { borrower: principal, loan-id: uint, payment-id: uint }
  {
    amount: uint,
    payment-date: uint,
    principal-portion: uint,
    interest-portion: uint
  }
)

;; Authorized service verifiers
(define-map authorized-verifiers principal bool)

;; Borrower loan counters
(define-map borrower-loan-count principal uint)

;; Borrower service record counters
(define-map borrower-service-count principal uint)

;; Borrower payment counters per loan
(define-map loan-payment-count { borrower: principal, loan-id: uint } uint)

;; Certified employers
(define-map certified-employers (string-ascii 100) bool)

;; Administrative Functions

(define-public (initialize)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers contract-owner true)
    (ok true)
  )
)

(define-public (update-forgiveness-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-threshold u0) err-invalid-parameters)
    (var-set forgiveness-threshold-years new-threshold)
    (ok true)
  )
)

(define-public (add-authorized-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers verifier true)
    (ok true)
  )
)

(define-public (remove-authorized-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete authorized-verifiers verifier)
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)

(define-public (certify-employer (employer-name (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set certified-employers employer-name true)
    (ok true)
  )
)

;; Borrower Functions

(define-public (register-borrower)
  (let
    (
      (borrower tx-sender)
      (existing (map-get? borrowers borrower))
    )
    (asserts! (var-get contract-paused) err-contract-paused)
    (asserts! (is-none existing) err-already-exists)
    (map-set borrowers borrower {
      registered-at: stacks-block-height,
      total-loans: u0,
      total-debt: u0,
      total-service-years: u0,
      forgiveness-applied: false,
      forgiveness-amount: u0,
      active: true
    })
    (var-set total-borrowers (+ (var-get total-borrowers) u1))
    (ok true)
  )
)

(define-public (register-loan (principal-amount uint) (interest-rate uint))
  (let
    (
      (borrower tx-sender)
      (borrower-data (unwrap! (map-get? borrowers borrower) err-not-found))
      (loan-count (default-to u0 (map-get? borrower-loan-count borrower)))
      (new-loan-id (+ loan-count u1))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (> principal-amount u0) err-invalid-amount)
    (asserts! (<= interest-rate u10000) err-invalid-parameters)
    
    (map-set loans
      { borrower: borrower, loan-id: new-loan-id }
      {
        original-principal: principal-amount,
        current-balance: principal-amount,
        interest-rate: interest-rate,
        origination-date: stacks-block-height,
        payment-count: u0,
        total-paid: u0,
        forgiveness-applied: u0,
        active: true
      }
    )
    
    (map-set borrower-loan-count borrower new-loan-id)
    
    (map-set borrowers borrower
      (merge borrower-data {
        total-loans: (+ (get total-loans borrower-data) u1),
        total-debt: (+ (get total-debt borrower-data) principal-amount)
      })
    )
    
    (var-set total-loans-registered (+ (var-get total-loans-registered) u1))
    (ok new-loan-id)
  )
)

(define-public (submit-payment (loan-id uint) (payment-amount uint))
  (let
    (
      (borrower tx-sender)
      (loan-key { borrower: borrower, loan-id: loan-id })
      (loan-data (unwrap! (map-get? loans loan-key) err-not-found))
      (borrower-data (unwrap! (map-get? borrowers borrower) err-not-found))
      (current-balance (get current-balance loan-data))
      (interest-portion (/ (* current-balance (get interest-rate loan-data)) u10000))
      (principal-portion (if (> payment-amount interest-portion)
                            (- payment-amount interest-portion)
                            u0))
      (new-balance (if (>= payment-amount current-balance)
                      u0
                      (- current-balance principal-portion)))
      (payment-count (default-to u0 (map-get? loan-payment-count loan-key)))
      (new-payment-id (+ payment-count u1))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (> payment-amount u0) err-invalid-amount)
    (asserts! (get active loan-data) err-not-found)
    
    (map-set payment-history
      { borrower: borrower, loan-id: loan-id, payment-id: new-payment-id }
      {
        amount: payment-amount,
        payment-date: stacks-block-height,
        principal-portion: principal-portion,
        interest-portion: interest-portion
      }
    )
    
    (map-set loans loan-key
      (merge loan-data {
        current-balance: new-balance,
        payment-count: (+ (get payment-count loan-data) u1),
        total-paid: (+ (get total-paid loan-data) payment-amount),
        active: (> new-balance u0)
      })
    )
    
    (map-set loan-payment-count loan-key new-payment-id)
    
    (map-set borrowers borrower
      (merge borrower-data {
        total-debt: (- (get total-debt borrower-data) principal-portion)
      })
    )
    
    (ok new-balance)
  )
)

(define-public (apply-for-forgiveness)
  (let
    (
      (borrower tx-sender)
      (borrower-data (unwrap! (map-get? borrowers borrower) err-not-found))
      (service-years (get total-service-years borrower-data))
      (threshold (var-get forgiveness-threshold-years))
      (eligible (>= service-years threshold))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! eligible err-not-eligible)
    (asserts! (not (get forgiveness-applied borrower-data)) err-already-forgiven)
    (asserts! (> (get total-debt borrower-data) u0) err-invalid-amount)
    
    (let
      (
        (forgiveness-amount (calculate-forgiveness-internal borrower service-years threshold))
      )
      (map-set borrowers borrower
        (merge borrower-data {
          forgiveness-applied: true,
          forgiveness-amount: forgiveness-amount,
          total-debt: (if (>= forgiveness-amount (get total-debt borrower-data))
                         u0
                         (- (get total-debt borrower-data) forgiveness-amount))
        })
      )
      
      (var-set total-amount-forgiven (+ (var-get total-amount-forgiven) forgiveness-amount))
      (ok forgiveness-amount)
    )
  )
)

;; Verifier Functions

(define-public (submit-service-record
    (borrower principal)
    (employer-name (string-ascii 100))
    (start-date uint)
    (end-date uint)
  )
  (let
    (
      (verifier tx-sender)
      (borrower-data (unwrap! (map-get? borrowers borrower) err-not-found))
      (record-count (default-to u0 (map-get? borrower-service-count borrower)))
      (new-record-id (+ record-count u1))
      (service-duration (if (> end-date start-date) (- end-date start-date) u0))
      (service-years (/ service-duration u52560))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (default-to false (map-get? authorized-verifiers verifier)) err-unauthorized)
    (asserts! (< start-date end-date) err-invalid-dates)
    (asserts! (> service-years u0) err-invalid-parameters)
    
    (map-set service-records
      { borrower: borrower, record-id: new-record-id }
      {
        employer-name: employer-name,
        start-date: start-date,
        end-date: end-date,
        verified: true,
        verifier: verifier,
        service-years: service-years,
        submitted-at: stacks-block-height
      }
    )
    
    (map-set borrower-service-count borrower new-record-id)
    
    (map-set borrowers borrower
      (merge borrower-data {
        total-service-years: (+ (get total-service-years borrower-data) service-years)
      })
    )
    
    (ok new-record-id)
  )
)

(define-public (update-service-status (borrower principal) (record-id uint) (verified bool))
  (let
    (
      (verifier tx-sender)
      (record-key { borrower: borrower, record-id: record-id })
      (record-data (unwrap! (map-get? service-records record-key) err-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-contract-paused)
    (asserts! (default-to false (map-get? authorized-verifiers verifier)) err-unauthorized)
    
    (map-set service-records record-key
      (merge record-data { verified: verified, verifier: verifier })
    )
    
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-borrower-info (borrower principal))
  (map-get? borrowers borrower)
)

(define-read-only (get-loan-details (borrower principal) (loan-id uint))
  (map-get? loans { borrower: borrower, loan-id: loan-id })
)

(define-read-only (get-service-record (borrower principal) (record-id uint))
  (map-get? service-records { borrower: borrower, record-id: record-id })
)

(define-read-only (get-payment-details (borrower principal) (loan-id uint) (payment-id uint))
  (map-get? payment-history { borrower: borrower, loan-id: loan-id, payment-id: payment-id })
)

(define-read-only (check-forgiveness-eligibility (borrower principal))
  (match (map-get? borrowers borrower)
    borrower-data
      (ok {
        eligible: (>= (get total-service-years borrower-data) (var-get forgiveness-threshold-years)),
        service-years: (get total-service-years borrower-data),
        required-years: (var-get forgiveness-threshold-years),
        already-applied: (get forgiveness-applied borrower-data)
      })
    err-not-found
  )
)

(define-read-only (calculate-forgiveness-amount (borrower principal))
  (match (map-get? borrowers borrower)
    borrower-data
      (let
        (
          (service-years (get total-service-years borrower-data))
          (threshold (var-get forgiveness-threshold-years))
          (total-debt (get total-debt borrower-data))
        )
        (ok (calculate-forgiveness-internal borrower service-years threshold))
      )
    err-not-found
  )
)

(define-read-only (is-authorized-verifier (verifier principal))
  (default-to false (map-get? authorized-verifiers verifier))
)

(define-read-only (is-certified-employer (employer-name (string-ascii 100)))
  (default-to false (map-get? certified-employers employer-name))
)

(define-read-only (get-contract-stats)
  (ok {
    total-borrowers: (var-get total-borrowers),
    total-loans: (var-get total-loans-registered),
    total-forgiven: (var-get total-amount-forgiven),
    forgiveness-threshold: (var-get forgiveness-threshold-years),
    paused: (var-get contract-paused)
  })
)

(define-read-only (get-borrower-loan-count (borrower principal))
  (default-to u0 (map-get? borrower-loan-count borrower))
)

(define-read-only (get-borrower-service-count (borrower principal))
  (default-to u0 (map-get? borrower-service-count borrower))
)

(define-read-only (get-loan-payment-count (borrower principal) (loan-id uint))
  (default-to u0 (map-get? loan-payment-count { borrower: borrower, loan-id: loan-id }))
)

;; Private Functions

(define-private (calculate-forgiveness-internal (borrower principal) (service-years uint) (threshold uint))
  (let
    (
      (borrower-data (unwrap-panic (map-get? borrowers borrower)))
      (total-debt (get total-debt borrower-data))
      (loan-count (get total-loans borrower-data))
    )
    (if (>= service-years threshold)
      total-debt
      (/ (* total-debt service-years) threshold)
    )
  )
)

;; title: loan-forgiveness-tracker
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

