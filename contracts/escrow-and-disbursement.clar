;; Escrow and Disbursement Contract
;; Manages secure payment flow with delivery verification

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INVALID-AMOUNT (err u201))
(define-constant ERR-ESCROW-NOT-FOUND (err u202))
(define-constant ERR-ESCROW-ALREADY-EXISTS (err u203))
(define-constant ERR-INVALID-STATUS (err u204))
(define-constant ERR-INSUFFICIENT-BALANCE (err u205))
(define-constant ERR-ALREADY-VERIFIED (err u206))
(define-constant ERR-NOT-VERIFIED (err u207))
(define-constant ERR-TRANSFER-FAILED (err u208))
(define-constant ERR-DISBURSEMENT-NOT-FOUND (err u209))

;; Escrow Status Types
(define-constant STATUS-FUNDED u0)
(define-constant STATUS-PENDING-VERIFICATION u1)
(define-constant STATUS-VERIFIED u2)
(define-constant STATUS-DISBURSED u3)
(define-constant STATUS-REFUNDED u4)

;; Data Variables
(define-data-var escrow-nonce uint u0)
(define-data-var disbursement-nonce uint u0)

;; Data Maps
(define-map escrows
  { escrow-id: uint }
  {
    order-id: uint,
    financier: principal,
    vendor: principal,
    farmer: principal,
    amount: uint,
    status: uint,
    created-at: uint,
    verified-at: (optional uint),
    disbursed-at: (optional uint)
  }
)

(define-map delivery-proofs
  { escrow-id: uint }
  {
    proof-hash: (buff 32),
    submitted-by: principal,
    submitted-at: uint,
    verified: bool,
    verifier: (optional principal)
  }
)

(define-map disbursements
  { disbursement-id: uint }
  {
    escrow-id: uint,
    recipient: principal,
    amount: uint,
    disbursed-at: uint,
    transaction-memo: (string-ascii 256)
  }
)

(define-map escrow-balances
  { escrow-id: uint }
  { balance: uint }
)

(define-map vendor-disbursements
  { vendor: principal, disbursement-id: uint }
  { exists: bool }
)

;; Read-only functions
(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrows { escrow-id: escrow-id })
)

(define-read-only (get-delivery-proof (escrow-id uint))
  (map-get? delivery-proofs { escrow-id: escrow-id })
)

(define-read-only (get-disbursement (disbursement-id uint))
  (map-get? disbursements { disbursement-id: disbursement-id })
)

(define-read-only (get-escrow-balance (escrow-id uint))
  (default-to
    { balance: u0 }
    (map-get? escrow-balances { escrow-id: escrow-id })
  )
)

(define-read-only (is-escrow-verified (escrow-id uint))
  (match (get-delivery-proof escrow-id)
    proof (ok (get verified proof))
    (ok false)
  )
)

(define-read-only (get-escrow-status (escrow-id uint))
  (match (get-escrow escrow-id)
    escrow-info (ok (get status escrow-info))
    (err ERR-ESCROW-NOT-FOUND)
  )
)

(define-read-only (get-escrow-count)
  (ok (var-get escrow-nonce))
)

(define-read-only (get-disbursement-count)
  (ok (var-get disbursement-nonce))
)

;; Public functions
(define-public (create-escrow
  (order-id uint)
  (vendor principal)
  (farmer principal)
  (amount uint)
)
  (let (
    (escrow-id (+ (var-get escrow-nonce) u1))
    (financier tx-sender)
  )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (is-none (map-get? escrows { escrow-id: escrow-id })) ERR-ESCROW-ALREADY-EXISTS)
    
    (map-set escrows
      { escrow-id: escrow-id }
      {
        order-id: order-id,
        financier: financier,
        vendor: vendor,
        farmer: farmer,
        amount: amount,
        status: STATUS-FUNDED,
        created-at: stacks-block-height,
        verified-at: none,
        disbursed-at: none
      }
    )
    
    (map-set escrow-balances
      { escrow-id: escrow-id }
      { balance: amount }
    )
    
    (var-set escrow-nonce escrow-id)
    (ok escrow-id)
  )
)

(define-public (fund-escrow (escrow-id uint) (amount uint))
  (let (
    (escrow (unwrap! (get-escrow escrow-id) ERR-ESCROW-NOT-FOUND))
    (balance-info (get-escrow-balance escrow-id))
  )
    (asserts! (is-eq tx-sender (get financier escrow)) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    (map-set escrow-balances
      { escrow-id: escrow-id }
      { balance: (+ (get balance balance-info) amount) }
    )
    
    (ok true)
  )
)

(define-public (submit-delivery-proof
  (escrow-id uint)
  (proof-hash (buff 32))
)
  (let (
    (escrow (unwrap! (get-escrow escrow-id) ERR-ESCROW-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get vendor escrow)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status escrow) STATUS-FUNDED) ERR-INVALID-STATUS)
    
    (map-set delivery-proofs
      { escrow-id: escrow-id }
      {
        proof-hash: proof-hash,
        submitted-by: tx-sender,
        submitted-at: stacks-block-height,
        verified: false,
        verifier: none
      }
    )
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow { status: STATUS-PENDING-VERIFICATION })
    )
    
    (ok true)
  )
)

(define-public (verify-delivery (escrow-id uint))
  (let (
    (escrow (unwrap! (get-escrow escrow-id) ERR-ESCROW-NOT-FOUND))
    (proof (unwrap! (get-delivery-proof escrow-id) ERR-NOT-VERIFIED))
  )
    (asserts! (or 
      (is-eq tx-sender (get farmer escrow))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status escrow) STATUS-PENDING-VERIFICATION) ERR-INVALID-STATUS)
    (asserts! (not (get verified proof)) ERR-ALREADY-VERIFIED)
    
    (map-set delivery-proofs
      { escrow-id: escrow-id }
      (merge proof {
        verified: true,
        verifier: (some tx-sender)
      })
    )
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow {
        status: STATUS-VERIFIED,
        verified-at: (some stacks-block-height)
      })
    )
    
    (ok true)
  )
)

(define-public (disburse-to-vendor (escrow-id uint) (memo (string-ascii 256)))
  (let (
    (escrow (unwrap! (get-escrow escrow-id) ERR-ESCROW-NOT-FOUND))
    (balance-info (get-escrow-balance escrow-id))
    (disbursement-id (+ (var-get disbursement-nonce) u1))
  )
    (asserts! (or
      (is-eq tx-sender (get financier escrow))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status escrow) STATUS-VERIFIED) ERR-NOT-VERIFIED)
    (asserts! (>= (get balance balance-info) (get amount escrow)) ERR-INSUFFICIENT-BALANCE)
    
    (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get vendor escrow))))
    
    (map-set disbursements
      { disbursement-id: disbursement-id }
      {
        escrow-id: escrow-id,
        recipient: (get vendor escrow),
        amount: (get amount escrow),
        disbursed-at: stacks-block-height,
        transaction-memo: memo
      }
    )
    
    (map-set vendor-disbursements
      { vendor: (get vendor escrow), disbursement-id: disbursement-id }
      { exists: true }
    )
    
    (map-set escrow-balances
      { escrow-id: escrow-id }
      { balance: (- (get balance balance-info) (get amount escrow)) }
    )
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow {
        status: STATUS-DISBURSED,
        disbursed-at: (some stacks-block-height)
      })
    )
    
    (var-set disbursement-nonce disbursement-id)
    (ok disbursement-id)
  )
)

(define-public (refund-escrow (escrow-id uint))
  (let (
    (escrow (unwrap! (get-escrow escrow-id) ERR-ESCROW-NOT-FOUND))
    (balance-info (get-escrow-balance escrow-id))
  )
    (asserts! (or
      (is-eq tx-sender (get financier escrow))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (or
      (is-eq (get status escrow) STATUS-FUNDED)
      (is-eq (get status escrow) STATUS-PENDING-VERIFICATION)
    ) ERR-INVALID-STATUS)
    
    (let ((refund-amount (get balance balance-info)))
      (if (> refund-amount u0)
        (try! (as-contract (stx-transfer? refund-amount tx-sender (get financier escrow))))
        true
      )
    )
    
    (map-set escrow-balances
      { escrow-id: escrow-id }
      { balance: u0 }
    )
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow { status: STATUS-REFUNDED })
    )
    
    (ok true)
  )
)

(define-public (emergency-withdraw (escrow-id uint))
  (let (
    (escrow (unwrap! (get-escrow escrow-id) ERR-ESCROW-NOT-FOUND))
    (balance-info (get-escrow-balance escrow-id))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    (let ((withdraw-amount (get balance balance-info)))
      (if (> withdraw-amount u0)
        (try! (as-contract (stx-transfer? withdraw-amount tx-sender CONTRACT-OWNER)))
        true
      )
    )
    
    (map-set escrow-balances
      { escrow-id: escrow-id }
      { balance: u0 }
    )
    
    (ok true)
  )
)

(define-public (update-escrow-status (escrow-id uint) (new-status uint))
  (let (
    (escrow (unwrap! (get-escrow escrow-id) ERR-ESCROW-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow { status: new-status })
    )
    (ok true)
  )
)

;; title: escrow-and-disbursement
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

