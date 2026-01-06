;; Farmer Cooperative Export Credit DAO
;; A decentralized credit facility for farmer cooperatives based on verified export records

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-not-authorized (err u105))
(define-constant err-credit-limit-exceeded (err u106))
(define-constant err-low-credit-score (err u107))
(define-constant err-credit-not-found (err u108))
(define-constant err-already-repaid (err u109))
(define-constant err-invalid-repayment (err u110))
(define-constant err-member-inactive (err u111))
(define-constant err-paused (err u112))

;; Credit score thresholds
(define-constant min-credit-score u500)
(define-constant excellent-credit-threshold u800)
(define-constant good-credit-threshold u650)

;; Credit limit multipliers based on tier
(define-constant tier-bronze-multiplier u50)
(define-constant tier-silver-multiplier u100)
(define-constant tier-gold-multiplier u150)
(define-constant tier-platinum-multiplier u200)

;; Time constants (in blocks)
(define-constant grace-period-blocks u4320)  ;; ~30 days
(define-constant default-threshold-blocks u12960)  ;; ~90 days

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-pool-balance uint u0)
(define-data-var total-credits-issued uint u0)
(define-data-var total-credits-outstanding uint u0)
(define-data-var total-members uint u0)
(define-data-var credit-request-counter uint u0)
(define-data-var export-record-counter uint u0)
(define-data-var interest-rate-basis-points uint u500)  ;; 5% annual

;; Data Maps
(define-map members
  principal
  {
    member-id: uint,
    registered-at: uint,
    total-exports: uint,
    export-count: uint,
    credit-score: uint,
    tier: (string-ascii 20),
    total-credit-received: uint,
    total-repaid: uint,
    active-credits: uint,
    default-count: uint,
    is-active: bool
  }
)

(define-map export-records
  uint
  {
    member: principal,
    export-value: uint,
    export-date: uint,
    verified-by: principal,
    destination-country: (string-ascii 50),
    product-type: (string-ascii 50)
  }
)

(define-map credit-records
  uint
  {
    member: principal,
    amount: uint,
    requested-at: uint,
    approved-at: uint,
    due-date: uint,
    repaid-amount: uint,
    interest-accrued: uint,
    status: (string-ascii 20),
    approved-by: principal
  }
)

(define-map member-credit-requests
  { member: principal, request-id: uint }
  bool
)

(define-map admins principal bool)

;; Authorization Functions
(define-read-only (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

(define-read-only (is-admin (account principal))
  (default-to false (map-get? admins account))
)

(define-public (add-admin (new-admin principal))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (ok (map-set admins new-admin true))
  )
)

(define-public (remove-admin (admin principal))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (ok (map-delete admins admin))
  )
)

;; Pause/Unpause Functions
(define-public (pause-contract)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (ok (var-set contract-paused true))
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (ok (var-set contract-paused false))
  )
)

(define-read-only (is-paused)
  (var-get contract-paused)
)

;; Member Management Functions
(define-public (register-member (new-member principal))
  (let
    (
      (current-members (var-get total-members))
      (member-id (+ current-members u1))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (or (is-contract-owner) (is-admin tx-sender)) err-not-authorized)
    (asserts! (is-none (map-get? members new-member)) err-already-exists)
    
    (map-set members new-member {
      member-id: member-id,
      registered-at: stacks-block-height,
      total-exports: u0,
      export-count: u0,
      credit-score: u500,
      tier: "bronze",
      total-credit-received: u0,
      total-repaid: u0,
      active-credits: u0,
      default-count: u0,
      is-active: true
    })
    
    (var-set total-members member-id)
    (ok member-id)
  )
)

(define-public (deactivate-member (member principal))
  (let
    (
      (member-data (unwrap! (map-get? members member) err-not-found))
    )
    (asserts! (or (is-contract-owner) (is-admin tx-sender)) err-not-authorized)
    
    (ok (map-set members member (merge member-data { is-active: false })))
  )
)

(define-public (reactivate-member (member principal))
  (let
    (
      (member-data (unwrap! (map-get? members member) err-not-found))
    )
    (asserts! (or (is-contract-owner) (is-admin tx-sender)) err-not-authorized)
    
    (ok (map-set members member (merge member-data { is-active: true })))
  )
)

;; Export Record Functions
(define-public (record-export 
    (member principal) 
    (export-value uint) 
    (destination (string-ascii 50))
    (product (string-ascii 50))
  )
  (let
    (
      (member-data (unwrap! (map-get? members member) err-not-found))
      (record-id (+ (var-get export-record-counter) u1))
      (new-total-exports (+ (get total-exports member-data) export-value))
      (new-export-count (+ (get export-count member-data) u1))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (or (is-contract-owner) (is-admin tx-sender)) err-not-authorized)
    (asserts! (> export-value u0) err-invalid-amount)
    (asserts! (get is-active member-data) err-member-inactive)
    
    ;; Record the export
    (map-set export-records record-id {
      member: member,
      export-value: export-value,
      export-date: stacks-block-height,
      verified-by: tx-sender,
      destination-country: destination,
      product-type: product
    })
    
    ;; Update member data
    (let
      (
        (new-credit-score (calculate-new-credit-score member-data new-total-exports new-export-count))
        (new-tier (determine-tier new-credit-score new-total-exports))
      )
      (map-set members member (merge member-data {
        total-exports: new-total-exports,
        export-count: new-export-count,
        credit-score: new-credit-score,
        tier: new-tier
      }))
    )
    
    (var-set export-record-counter record-id)
    (ok record-id)
  )
)

;; Credit Score Calculation
(define-private (calculate-new-credit-score 
    (member-data {member-id: uint, registered-at: uint, total-exports: uint, export-count: uint, 
                  credit-score: uint, tier: (string-ascii 20), total-credit-received: uint, 
                  total-repaid: uint, active-credits: uint, default-count: uint, is-active: bool})
    (new-total-exports uint)
    (new-export-count uint)
  )
  (let
    (
      (base-score u500)
      (export-volume-bonus (/ new-total-exports u10000))  ;; 1 point per 10k export value
      (export-frequency-bonus (* new-export-count u10))   ;; 10 points per export
      (repayment-ratio (if (> (get total-credit-received member-data) u0)
                          (/ (* (get total-repaid member-data) u100) (get total-credit-received member-data))
                          u100))
      (repayment-bonus (/ (* repayment-ratio u3) u1))     ;; Up to 300 points for 100% repayment
      (default-penalty (* (get default-count member-data) u50))  ;; -50 per default
      (longevity-bonus (/ (- stacks-block-height (get registered-at member-data)) u1440)) ;; 1 point per ~10 days
    )
    (let
      (
        (total-score (+ base-score 
                       (+ export-volume-bonus export-frequency-bonus)
                       (+ repayment-bonus longevity-bonus)))
        (adjusted-score (if (>= total-score default-penalty)
                           (- total-score default-penalty)
                           u0))
      )
      (if (> adjusted-score u1000) u1000 adjusted-score)
    )
  )
)

;; Tier Determination
(define-private (determine-tier (credit-score uint) (total-exports uint))
  (if (and (>= credit-score u800) (>= total-exports u1000000))
    "platinum"
    (if (and (>= credit-score u700) (>= total-exports u500000))
      "gold"
      (if (and (>= credit-score u600) (>= total-exports u200000))
        "silver"
        "bronze"
      )
    )
  )
)

;; Credit Limit Calculation
(define-read-only (get-credit-limit (member principal))
  (match (map-get? members member)
    member-data
      (let
        (
          (tier (get tier member-data))
          (total-exports (get total-exports member-data))
          (multiplier (if (is-eq tier "platinum")
                        tier-platinum-multiplier
                        (if (is-eq tier "gold")
                          tier-gold-multiplier
                          (if (is-eq tier "silver")
                            tier-silver-multiplier
                            tier-bronze-multiplier))))
        )
        (ok (/ (* total-exports multiplier) u100))
      )
    err-not-found
  )
)

;; Pool Management
(define-public (deposit-to-pool (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set total-pool-balance (+ (var-get total-pool-balance) amount))
    (ok true)
  )
)

(define-public (withdraw-from-pool (amount uint))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount (var-get total-pool-balance)) err-insufficient-funds)
    
    (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
    (var-set total-pool-balance (- (var-get total-pool-balance) amount))
    (ok true)
  )
)

;; Credit Request Functions
(define-public (request-credit (amount uint) (repayment-blocks uint))
  (let
    (
      (member-data (unwrap! (map-get? members tx-sender) err-not-found))
      (request-id (+ (var-get credit-request-counter) u1))
      (credit-limit (unwrap! (get-credit-limit tx-sender) err-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (get is-active member-data) err-member-inactive)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount credit-limit) err-credit-limit-exceeded)
    (asserts! (>= (get credit-score member-data) min-credit-score) err-low-credit-score)
    (asserts! (<= amount (var-get total-pool-balance)) err-insufficient-funds)
    (asserts! (> repayment-blocks grace-period-blocks) err-invalid-amount)
    
    (map-set credit-records request-id {
      member: tx-sender,
      amount: amount,
      requested-at: stacks-block-height,
      approved-at: u0,
      due-date: (+ stacks-block-height repayment-blocks),
      repaid-amount: u0,
      interest-accrued: (calculate-interest amount repayment-blocks),
      status: "pending",
      approved-by: contract-owner
    })
    
    (map-set member-credit-requests { member: tx-sender, request-id: request-id } true)
    (var-set credit-request-counter request-id)
    (ok request-id)
  )
)

(define-public (approve-credit (request-id uint))
  (let
    (
      (credit-data (unwrap! (map-get? credit-records request-id) err-credit-not-found))
      (member (get member credit-data))
      (amount (get amount credit-data))
      (member-data (unwrap! (map-get? members member) err-not-found))
    )
    (asserts! (or (is-contract-owner) (is-admin tx-sender)) err-not-authorized)
    (asserts! (is-eq (get status credit-data) "pending") err-not-authorized)
    (asserts! (<= amount (var-get total-pool-balance)) err-insufficient-funds)
    
    ;; Transfer funds to member
    (try! (as-contract (stx-transfer? amount tx-sender member)))
    
    ;; Update credit record
    (map-set credit-records request-id (merge credit-data {
      approved-at: stacks-block-height,
      status: "active",
      approved-by: tx-sender
    }))
    
    ;; Update member data
    (map-set members member (merge member-data {
      total-credit-received: (+ (get total-credit-received member-data) amount),
      active-credits: (+ (get active-credits member-data) u1)
    }))
    
    ;; Update pool tracking
    (var-set total-pool-balance (- (var-get total-pool-balance) amount))
    (var-set total-credits-issued (+ (var-get total-credits-issued) amount))
    (var-set total-credits-outstanding (+ (var-get total-credits-outstanding) amount))
    
    (ok true)
  )
)

(define-public (reject-credit (request-id uint))
  (let
    (
      (credit-data (unwrap! (map-get? credit-records request-id) err-credit-not-found))
    )
    (asserts! (or (is-contract-owner) (is-admin tx-sender)) err-not-authorized)
    (asserts! (is-eq (get status credit-data) "pending") err-not-authorized)
    
    (ok (map-set credit-records request-id (merge credit-data { status: "rejected" })))
  )
)

;; Interest Calculation
(define-private (calculate-interest (principal-amount uint) (blocks uint))
  (let
    (
      (annual-rate (var-get interest-rate-basis-points))
      (blocks-per-year u52560)  ;; ~365 days
      (interest (/ (* (* principal-amount annual-rate) blocks) (* blocks-per-year u10000)))
    )
    interest
  )
)

;; Repayment Functions
(define-public (repay-credit (request-id uint) (amount uint))
  (let
    (
      (credit-data (unwrap! (map-get? credit-records request-id) err-credit-not-found))
      (member (get member credit-data))
      (member-data (unwrap! (map-get? members member) err-not-found))
      (total-due (+ (get amount credit-data) (get interest-accrued credit-data)))
      (remaining-due (- total-due (get repaid-amount credit-data)))
    )
    (asserts! (is-eq tx-sender member) err-not-authorized)
    (asserts! (is-eq (get status credit-data) "active") err-already-repaid)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount remaining-due) err-invalid-repayment)
    
    ;; Transfer repayment to pool
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    (let
      (
        (new-repaid-amount (+ (get repaid-amount credit-data) amount))
        (is-fully-repaid (>= new-repaid-amount total-due))
      )
      ;; Update credit record
      (map-set credit-records request-id (merge credit-data {
        repaid-amount: new-repaid-amount,
        status: (if is-fully-repaid "repaid" "active")
      }))
      
      ;; Update member data
      (map-set members member (merge member-data {
        total-repaid: (+ (get total-repaid member-data) amount),
        active-credits: (if is-fully-repaid 
                          (- (get active-credits member-data) u1)
                          (get active-credits member-data))
      }))
      
      ;; Update pool
      (var-set total-pool-balance (+ (var-get total-pool-balance) amount))
      (var-set total-credits-outstanding (- (var-get total-credits-outstanding) amount))
      
      (ok is-fully-repaid)
    )
  )
)

(define-public (mark-as-defaulted (request-id uint))
  (let
    (
      (credit-data (unwrap! (map-get? credit-records request-id) err-credit-not-found))
      (member (get member credit-data))
      (member-data (unwrap! (map-get? members member) err-not-found))
    )
    (asserts! (or (is-contract-owner) (is-admin tx-sender)) err-not-authorized)
    (asserts! (is-eq (get status credit-data) "active") err-not-authorized)
    (asserts! (> stacks-block-height (+ (get due-date credit-data) default-threshold-blocks)) err-not-authorized)
    
    ;; Update credit record
    (map-set credit-records request-id (merge credit-data { status: "defaulted" }))
    
    ;; Update member data
    (map-set members member (merge member-data {
      default-count: (+ (get default-count member-data) u1),
      active-credits: (- (get active-credits member-data) u1)
    }))
    
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-member-info (member principal))
  (ok (map-get? members member))
)

(define-read-only (get-export-record (record-id uint))
  (ok (map-get? export-records record-id))
)

(define-read-only (get-credit-record (request-id uint))
  (ok (map-get? credit-records request-id))
)

(define-read-only (get-pool-balance)
  (ok (var-get total-pool-balance))
)

(define-read-only (get-total-members)
  (ok (var-get total-members))
)

(define-read-only (get-total-credits-issued)
  (ok (var-get total-credits-issued))
)

(define-read-only (get-total-credits-outstanding)
  (ok (var-get total-credits-outstanding))
)

(define-read-only (get-interest-rate)
  (ok (var-get interest-rate-basis-points))
)

(define-public (set-interest-rate (new-rate uint))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (<= new-rate u2000) err-invalid-amount)  ;; Max 20%
    (ok (var-set interest-rate-basis-points new-rate))
  )
)

;; title: export-credit-pool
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

