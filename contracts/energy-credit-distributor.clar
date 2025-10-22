;; Energy Credit Distributor Contract
;; Automates distribution of energy credits and savings to cooperative members

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INVALID-AMOUNT (err u201))
(define-constant ERR-MEMBER-NOT-FOUND (err u202))
(define-constant ERR-DISTRIBUTION-FAILED (err u203))
(define-constant ERR-ALREADY-DISTRIBUTED (err u204))
(define-constant ERR-INVALID-PERIOD (err u205))
(define-constant ERR-NO-PRODUCTION (err u206))
(define-constant ERR-INSUFFICIENT-BALANCE (err u207))

;; Data Variables
(define-data-var total-energy-produced uint u0)
(define-data-var total-credits-distributed uint u0)
(define-data-var current-distribution-period uint u0)
(define-data-var maintenance-cost-pool uint u0)
(define-data-var surplus-revenue uint u0)
(define-data-var grid-rate-per-kwh uint u150) ;; in micro-units

;; Data Maps
(define-map production-records
  uint ;; period (month)
  {
    total-kwh: uint,
    timestamp: uint,
    weather-factor: uint,
    system-efficiency: uint,
    surplus-sold: uint
  }
)

(define-map member-credits
  { member: principal, period: uint }
  {
    energy-credits: uint,
    monetary-value: uint,
    rec-allocation: uint,
    distributed: bool,
    share-percentage: uint
  }
)

(define-map distribution-history
  uint ;; period
  {
    total-distributed: uint,
    members-count: uint,
    distribution-timestamp: uint,
    status: (string-ascii 20)
  }
)

(define-map maintenance-records
  uint ;; period
  {
    cost: uint,
    description: (string-ascii 100),
    timestamp: uint
  }
)

(define-map member-balances
  principal
  {
    total-credits: uint,
    total-rec: uint,
    last-claim: uint,
    lifetime-value: uint
  }
)

(define-map surplus-sales
  uint ;; period
  {
    kwh-sold: uint,
    revenue: uint,
    grid-rate: uint,
    timestamp: uint
  }
)

;; Read-only functions
(define-read-only (get-production-record (period uint))
  (map-get? production-records period)
)

(define-read-only (get-member-credit (member principal) (period uint))
  (map-get? member-credits { member: member, period: period })
)

(define-read-only (get-member-balance (member principal))
  (map-get? member-balances member)
)

(define-read-only (get-current-period)
  (var-get current-distribution-period)
)

(define-read-only (get-total-energy-produced)
  (var-get total-energy-produced)
)

(define-read-only (get-total-credits-distributed)
  (var-get total-credits-distributed)
)

(define-read-only (get-maintenance-cost-pool)
  (var-get maintenance-cost-pool)
)

(define-read-only (get-surplus-revenue)
  (var-get surplus-revenue)
)

(define-read-only (get-distribution-history (period uint))
  (map-get? distribution-history period)
)

(define-read-only (calculate-member-allocation (shares uint) (total-shares uint) (total-production uint))
  (if (is-eq total-shares u0)
    (ok u0)
    (ok (/ (* shares total-production) total-shares))
  )
)

(define-read-only (get-grid-rate)
  (var-get grid-rate-per-kwh)
)

;; Private functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (calculate-credit-value (kwh uint))
  (* kwh (var-get grid-rate-per-kwh))
)

;; Public functions
(define-public (record-production (period uint) (kwh-produced uint) (weather-factor uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> kwh-produced u0) ERR-INVALID-AMOUNT)
    
    (map-set production-records period {
      total-kwh: kwh-produced,
      timestamp: stacks-block-height,
      weather-factor: weather-factor,
      system-efficiency: u95,
      surplus-sold: u0
    })
    
    (var-set total-energy-produced (+ (var-get total-energy-produced) kwh-produced))
    (var-set current-distribution-period period)
    
    (ok true)
  )
)

(define-public (distribute-credits (member principal) (shares uint) (total-shares uint) (period uint))
  (let
    (
      (production (unwrap! (map-get? production-records period) ERR-NO-PRODUCTION))
      (total-kwh (get total-kwh production))
      (member-allocation (/ (* shares total-kwh) total-shares))
      (credit-value (calculate-credit-value member-allocation))
      (rec-amount (/ member-allocation u10)) ;; 1 REC per 10 kWh
      (share-pct (/ (* shares u10000) total-shares))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> total-shares u0) ERR-INVALID-AMOUNT)
    
    (map-set member-credits { member: member, period: period } {
      energy-credits: member-allocation,
      monetary-value: credit-value,
      rec-allocation: rec-amount,
      distributed: true,
      share-percentage: share-pct
    })
    
    (match (map-get? member-balances member)
      existing-balance
        (map-set member-balances member {
          total-credits: (+ (get total-credits existing-balance) member-allocation),
          total-rec: (+ (get total-rec existing-balance) rec-amount),
          last-claim: stacks-block-height,
          lifetime-value: (+ (get lifetime-value existing-balance) credit-value)
        })
      (map-set member-balances member {
        total-credits: member-allocation,
        total-rec: rec-amount,
        last-claim: stacks-block-height,
        lifetime-value: credit-value
      })
    )
    
    (var-set total-credits-distributed (+ (var-get total-credits-distributed) credit-value))
    
    (ok member-allocation)
  )
)

(define-public (record-surplus-sale (period uint) (kwh-sold uint) (revenue uint))
  (let
    (
      (production (unwrap! (map-get? production-records period) ERR-NO-PRODUCTION))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> kwh-sold u0) ERR-INVALID-AMOUNT)
    
    (map-set surplus-sales period {
      kwh-sold: kwh-sold,
      revenue: revenue,
      grid-rate: (var-get grid-rate-per-kwh),
      timestamp: stacks-block-height
    })
    
    (map-set production-records period (merge production {
      surplus-sold: kwh-sold
    }))
    
    (var-set surplus-revenue (+ (var-get surplus-revenue) revenue))
    
    (ok true)
  )
)

(define-public (record-maintenance-cost (period uint) (cost uint) (description (string-ascii 100)))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> cost u0) ERR-INVALID-AMOUNT)
    
    (map-set maintenance-records period {
      cost: cost,
      description: description,
      timestamp: stacks-block-height
    })
    
    (var-set maintenance-cost-pool (+ (var-get maintenance-cost-pool) cost))
    
    (ok true)
  )
)

(define-public (finalize-distribution (period uint) (member-count uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? production-records period)) ERR-NO-PRODUCTION)
    
    (map-set distribution-history period {
      total-distributed: (var-get total-credits-distributed),
      members-count: member-count,
      distribution-timestamp: stacks-block-height,
      status: "completed"
    })
    
    (ok true)
  )
)

(define-public (update-grid-rate (new-rate uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> new-rate u0) ERR-INVALID-AMOUNT)
    
    (var-set grid-rate-per-kwh new-rate)
    (ok true)
  )
)

(define-public (claim-credits (period uint))
  (let
    (
      (credit-record (unwrap! (map-get? member-credits { member: tx-sender, period: period }) ERR-MEMBER-NOT-FOUND))
    )
    (asserts! (get distributed credit-record) ERR-DISTRIBUTION-FAILED)
    
    (ok (get monetary-value credit-record))
  )
)

(define-public (forecast-production (expected-kwh uint) (weather-factor uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    
    (ok (/ (* expected-kwh weather-factor) u100))
  )
)

(define-public (deduct-maintenance (period uint))
  (let
    (
      (maintenance (unwrap! (map-get? maintenance-records period) ERR-MEMBER-NOT-FOUND))
      (cost (get cost maintenance))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (>= (var-get surplus-revenue) cost) ERR-INSUFFICIENT-BALANCE)
    
    (var-set surplus-revenue (- (var-get surplus-revenue) cost))
    (var-set maintenance-cost-pool (- (var-get maintenance-cost-pool) cost))
    
    (ok true)
  )
)

(define-public (get-member-share-value (member principal) (period uint))
  (match (map-get? member-credits { member: member, period: period })
    credit-data (ok (get monetary-value credit-data))
    ERR-MEMBER-NOT-FOUND
  )
)

;; title: energy-credit-distributor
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

