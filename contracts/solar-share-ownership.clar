;; Solar Share Ownership Contract
;; Manages the issuance, transfer, and governance of solar cooperative shares

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-MEMBER-NOT-FOUND (err u102))
(define-constant ERR-INSUFFICIENT-SHARES (err u103))
(define-constant ERR-ALREADY-MEMBER (err u104))
(define-constant ERR-INVALID-PRICE (err u105))
(define-constant ERR-TRANSFER-FAILED (err u106))
(define-constant ERR-MEMBER-EXISTS (err u107))

;; Data Variables
(define-data-var total-shares uint u0)
(define-data-var share-price uint u1000000) ;; Price in microSTX
(define-data-var total-members uint u0)
(define-data-var cooperative-balance uint u0)

;; Data Maps
(define-map members
  principal
  {
    shares: uint,
    energy-usage: uint,
    join-height: uint,
    is-active: bool,
    total-invested: uint
  }
)

(define-map member-profiles
  principal
  {
    monthly-kwh-usage: uint,
    address-hash: (buff 32),
    member-type: (string-ascii 20)
  }
)

(define-map share-valuations
  uint ;; block height
  {
    price: uint,
    system-performance: uint,
    local-energy-rate: uint
  }
)

(define-map buyback-requests
  principal
  {
    shares-to-sell: uint,
    requested-at: uint,
    status: (string-ascii 10)
  }
)

;; Read-only functions
(define-read-only (get-member-info (member principal))
  (map-get? members member)
)

(define-read-only (get-member-profile (member principal))
  (map-get? member-profiles member)
)

(define-read-only (get-total-shares)
  (var-get total-shares)
)

(define-read-only (get-share-price)
  (var-get share-price)
)

(define-read-only (get-total-members)
  (var-get total-members)
)

(define-read-only (get-voting-power (member principal))
  (match (map-get? members member)
    member-data (ok (get shares member-data))
    ERR-MEMBER-NOT-FOUND
  )
)

(define-read-only (calculate-share-value (shares uint))
  (ok (* shares (var-get share-price)))
)

(define-read-only (get-buyback-request (member principal))
  (map-get? buyback-requests member)
)

(define-read-only (is-member (address principal))
  (match (map-get? members address)
    member-data (ok (get is-active member-data))
    (ok false)
  )
)

(define-read-only (get-cooperative-balance)
  (var-get cooperative-balance)
)

;; Private functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

;; Public functions
(define-public (register-member (member principal) (initial-shares uint) (monthly-usage uint))
  (let
    (
      (existing-member (map-get? members member))
      (share-cost (* initial-shares (var-get share-price)))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-none existing-member) ERR-ALREADY-MEMBER)
    (asserts! (> initial-shares u0) ERR-INVALID-AMOUNT)
    
    (map-set members member {
      shares: initial-shares,
      energy-usage: monthly-usage,
      join-height: stacks-block-height,
      is-active: true,
      total-invested: share-cost
    })
    
    (map-set member-profiles member {
      monthly-kwh-usage: monthly-usage,
      address-hash: (sha256 (unwrap-panic (to-consensus-buff? member))),
      member-type: "standard"
    })
    
    (var-set total-shares (+ (var-get total-shares) initial-shares))
    (var-set total-members (+ (var-get total-members) u1))
    (var-set cooperative-balance (+ (var-get cooperative-balance) share-cost))
    
    (ok true)
  )
)

(define-public (purchase-shares (amount uint))
  (let
    (
      (member-data (unwrap! (map-get? members tx-sender) ERR-MEMBER-NOT-FOUND))
      (share-cost (* amount (var-get share-price)))
      (current-shares (get shares member-data))
    )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (get is-active member-data) ERR-NOT-AUTHORIZED)
    
    (map-set members tx-sender (merge member-data {
      shares: (+ current-shares amount),
      total-invested: (+ (get total-invested member-data) share-cost)
    }))
    
    (var-set total-shares (+ (var-get total-shares) amount))
    (var-set cooperative-balance (+ (var-get cooperative-balance) share-cost))
    
    (ok amount)
  )
)

(define-public (transfer-shares (recipient principal) (amount uint))
  (let
    (
      (sender-data (unwrap! (map-get? members tx-sender) ERR-MEMBER-NOT-FOUND))
      (recipient-data (unwrap! (map-get? members recipient) ERR-MEMBER-NOT-FOUND))
      (sender-shares (get shares sender-data))
      (recipient-shares (get shares recipient-data))
    )
    (asserts! (>= sender-shares amount) ERR-INSUFFICIENT-SHARES)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (get is-active sender-data) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active recipient-data) ERR-NOT-AUTHORIZED)
    
    (map-set members tx-sender (merge sender-data {
      shares: (- sender-shares amount)
    }))
    
    (map-set members recipient (merge recipient-data {
      shares: (+ recipient-shares amount)
    }))
    
    (ok true)
  )
)

(define-public (request-buyback (shares-amount uint))
  (let
    (
      (member-data (unwrap! (map-get? members tx-sender) ERR-MEMBER-NOT-FOUND))
    )
    (asserts! (>= (get shares member-data) shares-amount) ERR-INSUFFICIENT-SHARES)
    (asserts! (> shares-amount u0) ERR-INVALID-AMOUNT)
    
    (map-set buyback-requests tx-sender {
      shares-to-sell: shares-amount,
      requested-at: stacks-block-height,
      status: "pending"
    })
    
    (ok true)
  )
)

(define-public (process-buyback (member principal))
  (let
    (
      (buyback (unwrap! (map-get? buyback-requests member) ERR-MEMBER-NOT-FOUND))
      (member-data (unwrap! (map-get? members member) ERR-MEMBER-NOT-FOUND))
      (shares-to-buyback (get shares-to-sell buyback))
      (buyback-value (* shares-to-buyback (var-get share-price)))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status buyback) "pending") ERR-NOT-AUTHORIZED)
    
    (map-set members member (merge member-data {
      shares: (- (get shares member-data) shares-to-buyback)
    }))
    
    (map-set buyback-requests member (merge buyback {
      status: "completed"
    }))
    
    (var-set total-shares (- (var-get total-shares) shares-to-buyback))
    (var-set cooperative-balance (- (var-get cooperative-balance) buyback-value))
    
    (ok buyback-value)
  )
)

(define-public (update-share-price (new-price uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> new-price u0) ERR-INVALID-PRICE)
    
    (map-set share-valuations stacks-block-height {
      price: new-price,
      system-performance: u100,
      local-energy-rate: u150
    })
    
    (var-set share-price new-price)
    (ok true)
  )
)

(define-public (update-member-usage (new-usage uint))
  (let
    (
      (member-data (unwrap! (map-get? members tx-sender) ERR-MEMBER-NOT-FOUND))
      (profile (unwrap! (map-get? member-profiles tx-sender) ERR-MEMBER-NOT-FOUND))
    )
    (asserts! (get is-active member-data) ERR-NOT-AUTHORIZED)
    
    (map-set members tx-sender (merge member-data {
      energy-usage: new-usage
    }))
    
    (map-set member-profiles tx-sender (merge profile {
      monthly-kwh-usage: new-usage
    }))
    
    (ok true)
  )
)

(define-public (deactivate-member (member principal))
  (let
    (
      (member-data (unwrap! (map-get? members member) ERR-MEMBER-NOT-FOUND))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    
    (map-set members member (merge member-data {
      is-active: false
    }))
    
    (ok true)
  )
)

(define-public (reactivate-member (member principal))
  (let
    (
      (member-data (unwrap! (map-get? members member) ERR-MEMBER-NOT-FOUND))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    
    (map-set members member (merge member-data {
      is-active: true
    }))
    
    (ok true)
  )
)

;; title: solar-share-ownership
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

