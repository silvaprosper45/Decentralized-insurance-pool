;; Mutual Risk Coordinator Contract
;; Community-based mutual insurance with shared risk and democratic claims processing

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-member (err u101))
(define-constant err-already-member (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-claim-not-found (err u104))
(define-constant err-claim-already-processed (err u105))
(define-constant err-already-voted (err u106))
(define-constant err-voting-closed (err u107))
(define-constant err-unauthorized (err u108))
(define-constant err-below-solvency (err u109))
(define-constant err-premium-overdue (err u110))

;; Claim status
(define-constant status-pending u1)
(define-constant status-voting u2)
(define-constant status-approved u3)
(define-constant status-rejected u4)
(define-constant status-paid u5)

;; Configuration
(define-data-var min-solvency-ratio uint u150) ;; 150% solvency required
(define-data-var premium-amount uint u1000000) ;; 1 STX per month
(define-data-var voting-period uint u1440) ;; ~10 days in blocks
(define-data-var approval-threshold uint u60) ;; 60% votes needed
(define-data-var claim-nonce uint u0)
(define-data-var total-reserves uint u0)
(define-data-var total-claims-paid uint u0)

;; Data Maps
(define-map members
  { member: principal }
  {
    joined-at: uint,
    last-premium-paid: uint,
    total-premiums: uint,
    claims-filed: uint,
    active: bool
  }
)

(define-map claims
  { claim-id: uint }
  {
    claimant: principal,
    amount: uint,
    description: (string-ascii 256),
    filed-at: uint,
    voting-deadline: uint,
    status: uint,
    votes-for: uint,
    votes-against: uint,
    total-voters: uint
  }
)

(define-map claim-votes
  { claim-id: uint, voter: principal }
  { vote: bool, voted-at: uint }
)

(define-map premium-schedule
  { member: principal, period: uint }
  { paid: bool, amount: uint }
)

;; Read-only Functions
(define-read-only (get-member (member principal))
  (map-get? members { member: member })
)

(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

(define-read-only (get-vote (claim-id uint) (voter principal))
  (map-get? claim-votes { claim-id: claim-id, voter: voter })
)

(define-read-only (get-premium-status (member principal) (period uint))
  (map-get? premium-schedule { member: member, period: period })
)

(define-read-only (get-total-reserves)
  (ok (var-get total-reserves))
)

(define-read-only (get-total-claims-paid)
  (ok (var-get total-claims-paid))
)

(define-read-only (get-solvency-ratio)
  (let
    (
      (reserves (var-get total-reserves))
      (claims-paid (var-get total-claims-paid))
    )
    (if (is-eq claims-paid u0)
      (ok u999)
      (ok (/ (* reserves u100) claims-paid))
    )
  )
)

(define-read-only (is-member-active (member principal))
  (match (map-get? members { member: member })
    member-info (ok (get active member-info))
    (ok false)
  )
)

(define-read-only (get-claim-nonce)
  (ok (var-get claim-nonce))
)

(define-read-only (calculate-voting-result (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim-info
      (let
        (
          (votes-for (get votes-for claim-info))
          (votes-against (get votes-against claim-info))
          (total-votes (+ votes-for votes-against))
          (approval-pct (if (> total-votes u0)
            (/ (* votes-for u100) total-votes)
            u0
          ))
        )
        (ok {
          votes-for: votes-for,
          votes-against: votes-against,
          approval-percentage: approval-pct,
          meets-threshold: (>= approval-pct (var-get approval-threshold))
        })
      )
    err-claim-not-found
  )
)

;; Private Functions
(define-private (check-solvency (amount uint))
  (let
    (
      (reserves (var-get total-reserves))
      (new-reserves (- reserves amount))
      (claims-paid (var-get total-claims-paid))
      (new-claims-total (+ claims-paid amount))
      (new-ratio (if (> new-claims-total u0)
        (/ (* new-reserves u100) new-claims-total)
        u999
      ))
    )
    (>= new-ratio (var-get min-solvency-ratio))
  )
)

;; Public Functions
(define-public (join-pool)
  (let
    (
      (member tx-sender)
      (existing-member (map-get? members { member: member }))
    )
    (asserts! (is-none existing-member) err-already-member)
    
    ;; Pay first premium
    (try! (stx-transfer? (var-get premium-amount) member (as-contract tx-sender)))
    
    ;; Register member
    (map-set members
      { member: member }
      {
        joined-at: stacks-block-height,
        last-premium-paid: stacks-block-height,
        total-premiums: (var-get premium-amount),
        claims-filed: u0,
        active: true
      }
    )
    
    ;; Record premium payment
    (map-set premium-schedule
      { member: member, period: stacks-block-height }
      { paid: true, amount: (var-get premium-amount) }
    )
    
    ;; Update reserves
    (var-set total-reserves (+ (var-get total-reserves) (var-get premium-amount)))
    
    (ok true)
  )
)

(define-public (pay-premium)
  (let
    (
      (member tx-sender)
      (member-info (unwrap! (map-get? members { member: member }) err-not-member))
      (premium (var-get premium-amount))
    )
    (asserts! (get active member-info) err-unauthorized)
    
    ;; Transfer premium
    (try! (stx-transfer? premium member (as-contract tx-sender)))
    
    ;; Update member info
    (map-set members
      { member: member }
      (merge member-info {
        last-premium-paid: stacks-block-height,
        total-premiums: (+ (get total-premiums member-info) premium)
      })
    )
    
    ;; Record premium payment
    (map-set premium-schedule
      { member: member, period: stacks-block-height }
      { paid: true, amount: premium }
    )
    
    ;; Update reserves
    (var-set total-reserves (+ (var-get total-reserves) premium))
    
    (ok true)
  )
)

(define-public (file-claim (amount uint) (description (string-ascii 256)))
  (let
    (
      (claimant tx-sender)
      (member-info (unwrap! (map-get? members { member: claimant }) err-not-member))
      (claim-id (var-get claim-nonce))
      (voting-deadline (+ stacks-block-height (var-get voting-period)))
    )
    (asserts! (get active member-info) err-unauthorized)
    (asserts! (> amount u0) err-insufficient-funds)
    
    ;; Create claim
    (map-set claims
      { claim-id: claim-id }
      {
        claimant: claimant,
        amount: amount,
        description: description,
        filed-at: stacks-block-height,
        voting-deadline: voting-deadline,
        status: status-voting,
        votes-for: u0,
        votes-against: u0,
        total-voters: u0
      }
    )
    
    ;; Update member
    (map-set members
      { member: claimant }
      (merge member-info {
        claims-filed: (+ (get claims-filed member-info) u1)
      })
    )
    
    (var-set claim-nonce (+ claim-id u1))
    (ok claim-id)
  )
)

(define-public (vote-on-claim (claim-id uint) (approve bool))
  (let
    (
      (voter tx-sender)
      (member-info (unwrap! (map-get? members { member: voter }) err-not-member))
      (claim-info (unwrap! (map-get? claims { claim-id: claim-id }) err-claim-not-found))
      (existing-vote (map-get? claim-votes { claim-id: claim-id, voter: voter }))
    )
    (asserts! (get active member-info) err-unauthorized)
    (asserts! (is-none existing-vote) err-already-voted)
    (asserts! (is-eq (get status claim-info) status-voting) err-voting-closed)
    (asserts! (<= stacks-block-height (get voting-deadline claim-info)) err-voting-closed)
    
    ;; Record vote
    (map-set claim-votes
      { claim-id: claim-id, voter: voter }
      { vote: approve, voted-at: stacks-block-height }
    )
    
    ;; Update claim vote counts
    (map-set claims
      { claim-id: claim-id }
      (merge claim-info {
        votes-for: (if approve (+ (get votes-for claim-info) u1) (get votes-for claim-info)),
        votes-against: (if approve (get votes-against claim-info) (+ (get votes-against claim-info) u1)),
        total-voters: (+ (get total-voters claim-info) u1)
      })
    )
    
    (ok true)
  )
)

(define-public (finalize-claim (claim-id uint))
  (let
    (
      (claim-info (unwrap! (map-get? claims { claim-id: claim-id }) err-claim-not-found))
      (voting-result (unwrap! (calculate-voting-result claim-id) err-claim-not-found))
    )
    (asserts! (is-eq (get status claim-info) status-voting) err-claim-already-processed)
    (asserts! (> stacks-block-height (get voting-deadline claim-info)) err-voting-closed)
    
    (if (get meets-threshold voting-result)
      ;; Claim approved
      (begin
        (map-set claims
          { claim-id: claim-id }
          (merge claim-info { status: status-approved })
        )
        (ok true)
      )
      ;; Claim rejected
      (begin
        (map-set claims
          { claim-id: claim-id }
          (merge claim-info { status: status-rejected })
        )
        (ok false)
      )
    )
  )
)

(define-public (process-payout (claim-id uint))
  (let
    (
      (claim-info (unwrap! (map-get? claims { claim-id: claim-id }) err-claim-not-found))
      (claimant (get claimant claim-info))
      (amount (get amount claim-info))
    )
    (asserts! (is-eq (get status claim-info) status-approved) err-unauthorized)
    (asserts! (check-solvency amount) err-below-solvency)
    
    ;; Transfer payout
    (try! (as-contract (stx-transfer? amount tx-sender claimant)))
    
    ;; Update claim status
    (map-set claims
      { claim-id: claim-id }
      (merge claim-info { status: status-paid })
    )
    
    ;; Update reserves and claims paid
    (var-set total-reserves (- (var-get total-reserves) amount))
    (var-set total-claims-paid (+ (var-get total-claims-paid) amount))
    
    (ok amount)
  )
)

(define-public (deactivate-member (member principal))
  (let
    (
      (member-info (unwrap! (map-get? members { member: member }) err-not-member))
    )
    (asserts! (or 
      (is-eq tx-sender member)
      (is-eq tx-sender contract-owner)
    ) err-unauthorized)
    
    (ok (map-set members
      { member: member }
      (merge member-info { active: false })
    ))
  )
)

(define-public (update-premium-amount (new-amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set premium-amount new-amount))
  )
)

(define-public (update-solvency-ratio (new-ratio uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (>= new-ratio u100) err-below-solvency)
    (ok (var-set min-solvency-ratio new-ratio))
  )
)

(define-public (update-voting-period (new-period uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set voting-period new-period))
  )
)

(define-public (update-approval-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-threshold u100) err-unauthorized)
    (ok (var-set approval-threshold new-threshold))
  )
)

;; title: mutual-risk-coordinator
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

