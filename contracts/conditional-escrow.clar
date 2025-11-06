;; title: conditional-escrow
;; version: 1.0.0
;; summary: Automates escrow for real estate and M&A transactions
;; description: Holds funds with multi-signature control, integrates oracles, releases on milestones, manages disputes

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-invalid-amount (err u101))
(define-constant err-escrow-not-found (err u102))
(define-constant err-milestone-not-found (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-released (err u105))
(define-constant err-not-verified (err u106))
(define-constant err-dispute-active (err u107))
(define-constant err-invalid-status (err u108))

;; data vars
(define-data-var escrow-id-nonce uint u0)
(define-data-var milestone-id-nonce uint u0)
(define-data-var dispute-id-nonce uint u0)
(define-data-var total-escrowed uint u0)
(define-data-var total-released uint u0)

;; data maps
(define-map escrows
  uint
  {
    buyer: principal,
    seller: principal,
    agent: (optional principal),
    amount: uint,
    created-at: uint,
    status: (string-ascii 20),
    released-amount: uint,
    requires-oracle: bool,
    oracle: (optional principal)
  }
)

(define-map milestones
  uint
  {
    escrow-id: uint,
    description: (string-ascii 300),
    amount: uint,
    verification-required: bool,
    verified: bool,
    verified-by: (optional principal),
    verified-at: uint,
    released: bool
  }
)

(define-map approvals
  { escrow-id: uint, approver: principal }
  bool
)

(define-map disputes
  uint
  {
    escrow-id: uint,
    raised-by: principal,
    reason: (string-ascii 500),
    raised-at: uint,
    resolved: bool,
    resolution: (string-ascii 500),
    arbitrator: (optional principal)
  }
)

(define-map escrow-milestones
  { escrow-id: uint, milestone-index: uint }
  uint
)

(define-map milestone-counts
  uint
  uint
)

;; public functions

;; Create a new escrow
(define-public (create-escrow
    (seller principal)
    (agent (optional principal))
    (amount uint)
    (requires-oracle bool)
    (oracle (optional principal)))
  (let
    (
      (new-escrow-id (+ (var-get escrow-id-nonce) u1))
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    (map-set escrows new-escrow-id
      {
        buyer: tx-sender,
        seller: seller,
        agent: agent,
        amount: amount,
        created-at: stacks-block-height,
        status: "created",
        released-amount: u0,
        requires-oracle: requires-oracle,
        oracle: oracle
      }
    )
    
    (map-set milestone-counts new-escrow-id u0)
    (var-set escrow-id-nonce new-escrow-id)
    (ok new-escrow-id)
  )
)

;; Deposit funds into escrow
(define-public (deposit-funds (escrow-id uint) (amount uint))
  (let
    (
      (escrow (unwrap! (map-get? escrows escrow-id) err-escrow-not-found))
    )
    (asserts! (is-eq tx-sender (get buyer escrow)) err-not-authorized)
    (asserts! (is-eq (get status escrow) "created") err-invalid-status)
    (asserts! (is-eq amount (get amount escrow)) err-invalid-amount)
    
    (map-set escrows escrow-id
      (merge escrow { status: "funded" })
    )
    
    (var-set total-escrowed (+ (var-get total-escrowed) amount))
    (ok true)
  )
)

;; Create a milestone for an escrow
(define-public (create-milestone
    (escrow-id uint)
    (description (string-ascii 300))
    (amount uint)
    (verification-required bool))
  (let
    (
      (escrow (unwrap! (map-get? escrows escrow-id) err-escrow-not-found))
      (new-milestone-id (+ (var-get milestone-id-nonce) u1))
      (current-count (default-to u0 (map-get? milestone-counts escrow-id)))
    )
    (asserts! 
      (or 
        (is-eq tx-sender (get buyer escrow))
        (is-eq tx-sender (get seller escrow))
      )
      err-not-authorized
    )
    
    (map-set milestones new-milestone-id
      {
        escrow-id: escrow-id,
        description: description,
        amount: amount,
        verification-required: verification-required,
        verified: false,
        verified-by: none,
        verified-at: u0,
        released: false
      }
    )
    
    (map-set escrow-milestones
      { escrow-id: escrow-id, milestone-index: current-count }
      new-milestone-id
    )
    
    (map-set milestone-counts escrow-id (+ current-count u1))
    (var-set milestone-id-nonce new-milestone-id)
    (ok new-milestone-id)
  )
)

;; Verify a milestone (by oracle or authorized party)
(define-public (verify-milestone (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones milestone-id) err-milestone-not-found))
      (escrow (unwrap! (map-get? escrows (get escrow-id milestone)) err-escrow-not-found))
    )
    (asserts! (get verification-required milestone) err-invalid-status)
    (asserts! 
      (or
        (is-eq (some tx-sender) (get oracle escrow))
        (is-eq (some tx-sender) (get agent escrow))
        (is-eq tx-sender contract-owner)
      )
      err-not-authorized
    )
    
    (map-set milestones milestone-id
      (merge milestone
        {
          verified: true,
          verified-by: (some tx-sender),
          verified-at: stacks-block-height
        }
      )
    )
    (ok true)
  )
)

;; Approve release (multi-signature)
(define-public (approve-release (escrow-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrows escrow-id) err-escrow-not-found))
    )
    (asserts! 
      (or
        (is-eq tx-sender (get buyer escrow))
        (is-eq tx-sender (get seller escrow))
        (is-eq (some tx-sender) (get agent escrow))
      )
      err-not-authorized
    )
    
    (map-set approvals
      { escrow-id: escrow-id, approver: tx-sender }
      true
    )
    (ok true)
  )
)

;; Release milestone funds
(define-public (release-milestone (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones milestone-id) err-milestone-not-found))
      (escrow (unwrap! (map-get? escrows (get escrow-id milestone)) err-escrow-not-found))
      (buyer-approved (default-to false (map-get? approvals { escrow-id: (get escrow-id milestone), approver: (get buyer escrow) })))
      (seller-approved (default-to false (map-get? approvals { escrow-id: (get escrow-id milestone), approver: (get seller escrow) })))
    )
    (asserts! (not (get released milestone)) err-already-released)
    (asserts! (is-eq (get status escrow) "funded") err-invalid-status)
    
    ;; Check verification if required
    (asserts! 
      (or 
        (not (get verification-required milestone))
        (get verified milestone)
      )
      err-not-verified
    )
    
    ;; Check approvals
    (asserts! (and buyer-approved seller-approved) err-not-authorized)
    
    ;; Update milestone
    (map-set milestones milestone-id
      (merge milestone { released: true })
    )
    
    ;; Update escrow
    (map-set escrows (get escrow-id milestone)
      (merge escrow
        {
          released-amount: (+ (get released-amount escrow) (get amount milestone))
        }
      )
    )
    
    (var-set total-released (+ (var-get total-released) (get amount milestone)))
    (ok true)
  )
)

;; Raise a dispute
(define-public (raise-dispute
    (escrow-id uint)
    (reason (string-ascii 500)))
  (let
    (
      (escrow (unwrap! (map-get? escrows escrow-id) err-escrow-not-found))
      (new-dispute-id (+ (var-get dispute-id-nonce) u1))
    )
    (asserts! 
      (or
        (is-eq tx-sender (get buyer escrow))
        (is-eq tx-sender (get seller escrow))
      )
      err-not-authorized
    )
    
    (map-set disputes new-dispute-id
      {
        escrow-id: escrow-id,
        raised-by: tx-sender,
        reason: reason,
        raised-at: stacks-block-height,
        resolved: false,
        resolution: "",
        arbitrator: none
      }
    )
    
    (map-set escrows escrow-id
      (merge escrow { status: "disputed" })
    )
    
    (var-set dispute-id-nonce new-dispute-id)
    (ok new-dispute-id)
  )
)

;; Resolve dispute (by arbitrator)
(define-public (resolve-dispute
    (dispute-id uint)
    (resolution (string-ascii 500)))
  (let
    (
      (dispute (unwrap! (map-get? disputes dispute-id) err-escrow-not-found))
      (escrow (unwrap! (map-get? escrows (get escrow-id dispute)) err-escrow-not-found))
    )
    (asserts! 
      (or
        (is-eq (some tx-sender) (get agent escrow))
        (is-eq tx-sender contract-owner)
      )
      err-not-authorized
    )
    
    (map-set disputes dispute-id
      (merge dispute
        {
          resolved: true,
          resolution: resolution,
          arbitrator: (some tx-sender)
        }
      )
    )
    
    (map-set escrows (get escrow-id dispute)
      (merge escrow { status: "resolved" })
    )
    
    (ok true)
  )
)

;; Cancel escrow (before funding)
(define-public (cancel-escrow (escrow-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrows escrow-id) err-escrow-not-found))
    )
    (asserts! (is-eq tx-sender (get buyer escrow)) err-not-authorized)
    (asserts! (is-eq (get status escrow) "created") err-invalid-status)
    
    (map-set escrows escrow-id
      (merge escrow { status: "cancelled" })
    )
    (ok true)
  )
)

;; read only functions

;; Get escrow details
(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrows escrow-id)
)

;; Get milestone details
(define-read-only (get-milestone (milestone-id uint))
  (map-get? milestones milestone-id)
)

;; Get dispute details
(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes dispute-id)
)

;; Check if party has approved
(define-read-only (has-approved (escrow-id uint) (approver principal))
  (default-to false (map-get? approvals { escrow-id: escrow-id, approver: approver }))
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-escrows: (var-get escrow-id-nonce),
    total-milestones: (var-get milestone-id-nonce),
    total-disputes: (var-get dispute-id-nonce),
    total-escrowed: (var-get total-escrowed),
    total-released: (var-get total-released)
  }
)

;; Get escrow progress
(define-read-only (get-escrow-progress (escrow-id uint))
  (match (map-get? escrows escrow-id)
    escrow
      (ok {
        total-amount: (get amount escrow),
        released-amount: (get released-amount escrow),
        remaining: (- (get amount escrow) (get released-amount escrow)),
        percent-complete: (if (> (get amount escrow) u0)
          (/ (* (get released-amount escrow) u100) (get amount escrow))
          u0
        )
      })
    err-escrow-not-found
  )
)

;; Get milestone by escrow and index
(define-read-only (get-escrow-milestone (escrow-id uint) (index uint))
  (map-get? escrow-milestones { escrow-id: escrow-id, milestone-index: index })
)

