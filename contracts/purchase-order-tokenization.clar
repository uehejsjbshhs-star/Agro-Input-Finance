;; Purchase Order Tokenization Contract
;; Tokenizes purchase orders and creates liens on future harvest proceeds

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-ORDER-NOT-FOUND (err u102))
(define-constant ERR-ORDER-ALREADY-EXISTS (err u103))
(define-constant ERR-INVALID-STATUS (err u104))
(define-constant ERR-LIEN-NOT-FOUND (err u105))
(define-constant ERR-LIEN-ALREADY-EXISTS (err u106))
(define-constant ERR-INSUFFICIENT-CREDIT (err u107))
(define-constant ERR-ORDER-NOT-ACTIVE (err u108))

;; Order Status Types
(define-constant STATUS-PENDING u0)
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-FULFILLED u2)
(define-constant STATUS-CANCELLED u3)

;; Data Variables
(define-data-var order-nonce uint u0)
(define-data-var lien-nonce uint u0)

;; Data Maps
(define-map purchase-orders
  { order-id: uint }
  {
    farmer: principal,
    vendor: principal,
    financier: (optional principal),
    amount: uint,
    item-description: (string-ascii 256),
    status: uint,
    created-at: uint,
    fulfilled-at: (optional uint)
  }
)

(define-map liens
  { lien-id: uint }
  {
    order-id: uint,
    farmer: principal,
    secured-amount: uint,
    harvest-identifier: (string-ascii 128),
    priority-level: uint,
    created-at: uint,
    is-active: bool
  }
)

(define-map farmer-orders
  { farmer: principal, order-id: uint }
  { exists: bool }
)

(define-map credit-limits
  { farmer: principal }
  { limit: uint, used: uint }
)

(define-map order-liens
  { order-id: uint }
  { lien-id: uint }
)

;; Read-only functions
(define-read-only (get-purchase-order (order-id uint))
  (map-get? purchase-orders { order-id: order-id })
)

(define-read-only (get-lien (lien-id uint))
  (map-get? liens { lien-id: lien-id })
)

(define-read-only (get-lien-by-order (order-id uint))
  (match (map-get? order-liens { order-id: order-id })
    lien-info (map-get? liens { lien-id: (get lien-id lien-info) })
    none
  )
)

(define-read-only (get-credit-info (farmer principal))
  (default-to 
    { limit: u0, used: u0 }
    (map-get? credit-limits { farmer: farmer })
  )
)

(define-read-only (get-available-credit (farmer principal))
  (let (
    (credit-info (get-credit-info farmer))
    (limit (get limit credit-info))
    (used (get used credit-info))
  )
    (if (>= limit used)
      (ok (- limit used))
      (ok u0)
    )
  )
)

(define-read-only (is-order-active (order-id uint))
  (match (get-purchase-order order-id)
    order-info (ok (is-eq (get status order-info) STATUS-ACTIVE))
    (err ERR-ORDER-NOT-FOUND)
  )
)

(define-read-only (get-order-count)
  (ok (var-get order-nonce))
)

(define-read-only (get-lien-count)
  (ok (var-get lien-nonce))
)

;; Public functions
(define-public (create-purchase-order 
  (vendor principal)
  (amount uint)
  (item-description (string-ascii 256))
)
  (let (
    (order-id (+ (var-get order-nonce) u1))
    (farmer tx-sender)
    (credit-info (get-credit-info farmer))
    (available (- (get limit credit-info) (get used credit-info)))
  )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= available amount) ERR-INSUFFICIENT-CREDIT)
    (asserts! (is-none (map-get? purchase-orders { order-id: order-id })) ERR-ORDER-ALREADY-EXISTS)
    
    (map-set purchase-orders
      { order-id: order-id }
      {
        farmer: farmer,
        vendor: vendor,
        financier: none,
        amount: amount,
        item-description: item-description,
        status: STATUS-PENDING,
        created-at: stacks-block-height,
        fulfilled-at: none
      }
    )
    
    (map-set farmer-orders
      { farmer: farmer, order-id: order-id }
      { exists: true }
    )
    
    (map-set credit-limits
      { farmer: farmer }
      { limit: (get limit credit-info), used: (+ (get used credit-info) amount) }
    )
    
    (var-set order-nonce order-id)
    (ok order-id)
  )
)

(define-public (create-lien 
  (order-id uint)
  (harvest-identifier (string-ascii 128))
  (priority-level uint)
)
  (let (
    (lien-id (+ (var-get lien-nonce) u1))
    (order (unwrap! (get-purchase-order order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get farmer order)) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? order-liens { order-id: order-id })) ERR-LIEN-ALREADY-EXISTS)
    
    (map-set liens
      { lien-id: lien-id }
      {
        order-id: order-id,
        farmer: (get farmer order),
        secured-amount: (get amount order),
        harvest-identifier: harvest-identifier,
        priority-level: priority-level,
        created-at: stacks-block-height,
        is-active: true
      }
    )
    
    (map-set order-liens
      { order-id: order-id }
      { lien-id: lien-id }
    )
    
    (var-set lien-nonce lien-id)
    (ok lien-id)
  )
)

(define-public (activate-order (order-id uint) (financier-principal principal))
  (let (
    (order (unwrap! (get-purchase-order order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (or (is-eq tx-sender (get farmer order)) (is-eq tx-sender CONTRACT-OWNER)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-PENDING) ERR-INVALID-STATUS)
    
    (map-set purchase-orders
      { order-id: order-id }
      (merge order { 
        status: STATUS-ACTIVE,
        financier: (some financier-principal)
      })
    )
    (ok true)
  )
)

(define-public (fulfill-order (order-id uint))
  (let (
    (order (unwrap! (get-purchase-order order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (or 
      (is-eq tx-sender (get vendor order))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-ACTIVE) ERR-ORDER-NOT-ACTIVE)
    
    (map-set purchase-orders
      { order-id: order-id }
      (merge order {
        status: STATUS-FULFILLED,
        fulfilled-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

(define-public (cancel-order (order-id uint))
  (let (
    (order (unwrap! (get-purchase-order order-id) ERR-ORDER-NOT-FOUND))
    (credit-info (get-credit-info (get farmer order)))
  )
    (asserts! (or 
      (is-eq tx-sender (get farmer order))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-PENDING) ERR-INVALID-STATUS)
    
    (map-set purchase-orders
      { order-id: order-id }
      (merge order { status: STATUS-CANCELLED })
    )
    
    (map-set credit-limits
      { farmer: (get farmer order) }
      { 
        limit: (get limit credit-info), 
        used: (- (get used credit-info) (get amount order)) 
      }
    )
    
    (ok true)
  )
)

(define-public (release-lien (lien-id uint))
  (let (
    (lien (unwrap! (get-lien lien-id) ERR-LIEN-NOT-FOUND))
  )
    (asserts! (or 
      (is-eq tx-sender (get farmer lien))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    
    (map-set liens
      { lien-id: lien-id }
      (merge lien { is-active: false })
    )
    (ok true)
  )
)

(define-public (set-credit-limit (farmer principal) (limit uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (let (
      (current-info (get-credit-info farmer))
    )
      (map-set credit-limits
        { farmer: farmer }
        { limit: limit, used: (get used current-info) }
      )
      (ok true)
    )
  )
)

(define-public (reduce-credit-usage (farmer principal) (amount uint))
  (let (
    (credit-info (get-credit-info farmer))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get used credit-info) amount) ERR-INVALID-AMOUNT)
    
    (map-set credit-limits
      { farmer: farmer }
      { 
        limit: (get limit credit-info), 
        used: (- (get used credit-info) amount) 
      }
    )
    (ok true)
  )
)

;; title: purchase-order-tokenization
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

