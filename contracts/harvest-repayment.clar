;; Harvest Repayment Contract
;; Automates repayment waterfall upon harvest sale settlement

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-INVALID-AMOUNT (err u301))
(define-constant ERR-REPAYMENT-NOT-FOUND (err u302))
(define-constant ERR-REPAYMENT-ALREADY-EXISTS (err u303))
(define-constant ERR-INVALID-STATUS (err u304))
(define-constant ERR-INSUFFICIENT-FUNDS (err u305))
(define-constant ERR-ALREADY-PAID (err u306))
(define-constant ERR-INVALID-PRIORITY (err u307))
(define-constant ERR-HARVEST-NOT-FOUND (err u308))
(define-constant ERR-TRANSFER-FAILED (err u309))

;; Repayment Status Types
(define-constant STATUS-PENDING u0)
(define-constant STATUS-PARTIAL u1)
(define-constant STATUS-COMPLETED u2)
(define-constant STATUS-DEFAULTED u3)

;; Priority Levels
(define-constant PRIORITY-HIGH u1)
(define-constant PRIORITY-MEDIUM u2)
(define-constant PRIORITY-LOW u3)

;; Data Variables
(define-data-var repayment-nonce uint u0)
(define-data-var harvest-nonce uint u0)
(define-data-var payment-nonce uint u0)

;; Data Maps
(define-map repayment-schedules
  { repayment-id: uint }
  {
    order-id: uint,
    farmer: principal,
    financier: principal,
    total-amount: uint,
    amount-paid: uint,
    priority-level: uint,
    due-date: uint,
    status: uint,
    created-at: uint
  }
)

(define-map harvest-sales
  { harvest-id: uint }
  {
    farmer: principal,
    harvest-identifier: (string-ascii 128),
    sale-amount: uint,
    sale-date: uint,
    distributed: bool,
    remaining-amount: uint
  }
)

(define-map payment-records
  { payment-id: uint }
  {
    repayment-id: uint,
    harvest-id: uint,
    amount: uint,
    paid-to: principal,
    paid-at: uint,
    payment-type: (string-ascii 64)
  }
)

(define-map farmer-repayments
  { farmer: principal, repayment-id: uint }
  { exists: bool }
)

(define-map harvest-repayment-links
  { harvest-id: uint, repayment-id: uint }
  { linked: bool }
)

(define-map outstanding-balances
  { farmer: principal }
  { total-outstanding: uint, last-updated: uint }
)

;; Read-only functions
(define-read-only (get-repayment-schedule (repayment-id uint))
  (map-get? repayment-schedules { repayment-id: repayment-id })
)

(define-read-only (get-harvest-sale (harvest-id uint))
  (map-get? harvest-sales { harvest-id: harvest-id })
)

(define-read-only (get-payment-record (payment-id uint))
  (map-get? payment-records { payment-id: payment-id })
)

(define-read-only (get-outstanding-balance (farmer principal))
  (default-to
    { total-outstanding: u0, last-updated: u0 }
    (map-get? outstanding-balances { farmer: farmer })
  )
)

(define-read-only (get-remaining-balance (repayment-id uint))
  (match (get-repayment-schedule repayment-id)
    schedule (ok (- (get total-amount schedule) (get amount-paid schedule)))
    (err ERR-REPAYMENT-NOT-FOUND)
  )
)

(define-read-only (is-repayment-complete (repayment-id uint))
  (match (get-repayment-schedule repayment-id)
    schedule (ok (>= (get amount-paid schedule) (get total-amount schedule)))
    (err ERR-REPAYMENT-NOT-FOUND)
  )
)

(define-read-only (get-repayment-count)
  (ok (var-get repayment-nonce))
)

(define-read-only (get-harvest-count)
  (ok (var-get harvest-nonce))
)

(define-read-only (get-payment-count)
  (ok (var-get payment-nonce))
)

;; Public functions
(define-public (create-repayment-schedule
  (order-id uint)
  (financier principal)
  (total-amount uint)
  (priority-level uint)
  (due-date uint)
)
  (let (
    (repayment-id (+ (var-get repayment-nonce) u1))
    (farmer tx-sender)
    (outstanding (get-outstanding-balance farmer))
  )
    (asserts! (> total-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (and (>= priority-level PRIORITY-HIGH) (<= priority-level PRIORITY-LOW)) ERR-INVALID-PRIORITY)
    
    (map-set repayment-schedules
      { repayment-id: repayment-id }
      {
        order-id: order-id,
        farmer: farmer,
        financier: financier,
        total-amount: total-amount,
        amount-paid: u0,
        priority-level: priority-level,
        due-date: due-date,
        status: STATUS-PENDING,
        created-at: stacks-block-height
      }
    )
    
    (map-set farmer-repayments
      { farmer: farmer, repayment-id: repayment-id }
      { exists: true }
    )
    
    (map-set outstanding-balances
      { farmer: farmer }
      { 
        total-outstanding: (+ (get total-outstanding outstanding) total-amount),
        last-updated: stacks-block-height
      }
    )
    
    (var-set repayment-nonce repayment-id)
    (ok repayment-id)
  )
)

(define-public (register-harvest-sale
  (harvest-identifier (string-ascii 128))
  (sale-amount uint)
)
  (let (
    (harvest-id (+ (var-get harvest-nonce) u1))
    (farmer tx-sender)
  )
    (asserts! (> sale-amount u0) ERR-INVALID-AMOUNT)
    
    (map-set harvest-sales
      { harvest-id: harvest-id }
      {
        farmer: farmer,
        harvest-identifier: harvest-identifier,
        sale-amount: sale-amount,
        sale-date: stacks-block-height,
        distributed: false,
        remaining-amount: sale-amount
      }
    )
    
    (var-set harvest-nonce harvest-id)
    (ok harvest-id)
  )
)

(define-public (process-repayment
  (harvest-id uint)
  (repayment-id uint)
  (payment-amount uint)
)
  (let (
    (harvest (unwrap! (get-harvest-sale harvest-id) ERR-HARVEST-NOT-FOUND))
    (repayment (unwrap! (get-repayment-schedule repayment-id) ERR-REPAYMENT-NOT-FOUND))
    (payment-id (+ (var-get payment-nonce) u1))
    (remaining-debt (- (get total-amount repayment) (get amount-paid repayment)))
    (actual-payment (if (<= payment-amount remaining-debt) payment-amount remaining-debt))
    (outstanding (get-outstanding-balance (get farmer repayment)))
  )
    (asserts! (is-eq tx-sender (get farmer harvest)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get farmer harvest) (get farmer repayment)) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get remaining-amount harvest) actual-payment) ERR-INSUFFICIENT-FUNDS)
    (asserts! (> remaining-debt u0) ERR-ALREADY-PAID)
    
    (try! (stx-transfer? actual-payment tx-sender (get financier repayment)))
    
    (map-set payment-records
      { payment-id: payment-id }
      {
        repayment-id: repayment-id,
        harvest-id: harvest-id,
        amount: actual-payment,
        paid-to: (get financier repayment),
        paid-at: stacks-block-height,
        payment-type: "harvest-repayment"
      }
    )
    
    (let (
      (new-amount-paid (+ (get amount-paid repayment) actual-payment))
      (new-status (if (>= new-amount-paid (get total-amount repayment)) STATUS-COMPLETED STATUS-PARTIAL))
    )
      (map-set repayment-schedules
        { repayment-id: repayment-id }
        (merge repayment {
          amount-paid: new-amount-paid,
          status: new-status
        })
      )
    )
    
    (map-set harvest-sales
      { harvest-id: harvest-id }
      (merge harvest {
        remaining-amount: (- (get remaining-amount harvest) actual-payment)
      })
    )
    
    (map-set harvest-repayment-links
      { harvest-id: harvest-id, repayment-id: repayment-id }
      { linked: true }
    )
    
    (map-set outstanding-balances
      { farmer: (get farmer repayment) }
      {
        total-outstanding: (- (get total-outstanding outstanding) actual-payment),
        last-updated: stacks-block-height
      }
    )
    
    (var-set payment-nonce payment-id)
    (ok payment-id)
  )
)

(define-public (distribute-harvest-proceeds
  (harvest-id uint)
  (repayment-ids (list 10 uint))
)
  (let (
    (harvest (unwrap! (get-harvest-sale harvest-id) ERR-HARVEST-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get farmer harvest)) ERR-NOT-AUTHORIZED)
    (asserts! (not (get distributed harvest)) ERR-INVALID-STATUS)
    
    (map-set harvest-sales
      { harvest-id: harvest-id }
      (merge harvest { distributed: true })
    )
    
    (ok true)
  )
)

(define-public (mark-as-defaulted (repayment-id uint))
  (let (
    (repayment (unwrap! (get-repayment-schedule repayment-id) ERR-REPAYMENT-NOT-FOUND))
  )
    (asserts! (or
      (is-eq tx-sender (get financier repayment))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (> stacks-block-height (get due-date repayment)) ERR-INVALID-STATUS)
    (asserts! (< (get amount-paid repayment) (get total-amount repayment)) ERR-ALREADY-PAID)
    
    (map-set repayment-schedules
      { repayment-id: repayment-id }
      (merge repayment { status: STATUS-DEFAULTED })
    )
    
    (ok true)
  )
)

(define-public (update-repayment-status (repayment-id uint) (new-status uint))
  (let (
    (repayment (unwrap! (get-repayment-schedule repayment-id) ERR-REPAYMENT-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    (map-set repayment-schedules
      { repayment-id: repayment-id }
      (merge repayment { status: new-status })
    )
    (ok true)
  )
)

(define-public (manual-payment
  (repayment-id uint)
  (payment-amount uint)
)
  (let (
    (repayment (unwrap! (get-repayment-schedule repayment-id) ERR-REPAYMENT-NOT-FOUND))
    (payment-id (+ (var-get payment-nonce) u1))
    (remaining-debt (- (get total-amount repayment) (get amount-paid repayment)))
    (actual-payment (if (<= payment-amount remaining-debt) payment-amount remaining-debt))
    (outstanding (get-outstanding-balance (get farmer repayment)))
  )
    (asserts! (is-eq tx-sender (get farmer repayment)) ERR-NOT-AUTHORIZED)
    (asserts! (> remaining-debt u0) ERR-ALREADY-PAID)
    
    (try! (stx-transfer? actual-payment tx-sender (get financier repayment)))
    
    (map-set payment-records
      { payment-id: payment-id }
      {
        repayment-id: repayment-id,
        harvest-id: u0,
        amount: actual-payment,
        paid-to: (get financier repayment),
        paid-at: stacks-block-height,
        payment-type: "manual-payment"
      }
    )
    
    (let (
      (new-amount-paid (+ (get amount-paid repayment) actual-payment))
      (new-status (if (>= new-amount-paid (get total-amount repayment)) STATUS-COMPLETED STATUS-PARTIAL))
    )
      (map-set repayment-schedules
        { repayment-id: repayment-id }
        (merge repayment {
          amount-paid: new-amount-paid,
          status: new-status
        })
      )
    )
    
    (map-set outstanding-balances
      { farmer: (get farmer repayment) }
      {
        total-outstanding: (- (get total-outstanding outstanding) actual-payment),
        last-updated: stacks-block-height
      }
    )
    
    (var-set payment-nonce payment-id)
    (ok payment-id)
  )
)

(define-public (extend-due-date (repayment-id uint) (new-due-date uint))
  (let (
    (repayment (unwrap! (get-repayment-schedule repayment-id) ERR-REPAYMENT-NOT-FOUND))
  )
    (asserts! (or
      (is-eq tx-sender (get financier repayment))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (> new-due-date (get due-date repayment)) ERR-INVALID-AMOUNT)
    
    (map-set repayment-schedules
      { repayment-id: repayment-id }
      (merge repayment { due-date: new-due-date })
    )
    (ok true)
  )
)

;; title: harvest-repayment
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

