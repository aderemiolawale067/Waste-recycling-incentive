;; Recycling Reward Manager
;; Incentivize household recycling through verified waste separation and token rewards

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-not-found (err u101))
(define-constant err-invalid-input (err u102))
(define-constant err-already-registered (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-invalid-category (err u105))
(define-constant err-already-verified (err u106))

;; Reward rates per kg by waste category
(define-constant reward-plastic u10)
(define-constant reward-paper u8)
(define-constant reward-glass u12)
(define-constant reward-metal u15)
(define-constant reward-organic u5)

;; Data variables
(define-data-var household-nonce uint u0)
(define-data-var submission-nonce uint u0)
(define-data-var total-rewards-distributed uint u0)
(define-data-var total-waste-collected uint u0)

;; Data maps
;; Household profiles
(define-map households
  { id: uint }
  {
    address: principal,
    name: (string-ascii 100),
    location: (string-ascii 100),
    registration-date: uint,
    total-rewards: uint,
    total-submissions: uint,
    active: bool
  }
)

;; Household address to ID mapping
(define-map household-by-address
  { address: principal }
  { id: uint }
)

;; Recycling submissions
(define-map submissions
  { id: uint }
  {
    household-id: uint,
    submission-date: uint,
    waste-category: (string-ascii 20),
    weight-kg: uint,
    quality-score: uint,
    verified: bool,
    verified-by: (optional principal),
    verification-date: (optional uint),
    reward-amount: uint
  }
)

;; Category statistics per household
(define-map category-stats
  { household-id: uint, category: (string-ascii 20) }
  {
    total-weight: uint,
    submission-count: uint,
    last-submission: uint
  }
)

;; Collection agents authorized to verify
(define-map collection-agents
  { agent: principal }
  {
    authorized: bool,
    region: (string-ascii 50),
    verifications-count: uint
  }
)

;; Reward tiers for incentivizing consistent participation
(define-map reward-tiers
  { tier: uint }
  {
    name: (string-ascii 50),
    min-submissions: uint,
    bonus-percentage: uint
  }
)

;; Global statistics
(define-map global-category-stats
  { category: (string-ascii 20) }
  {
    total-weight: uint,
    total-submissions: uint
  }
)

;; Public functions

;; Register a new household
(define-public (register-household (name (string-ascii 100)) (location (string-ascii 100)))
  (let
    (
      (household-id (+ (var-get household-nonce) u1))
      (existing (map-get? household-by-address { address: tx-sender }))
    )
    (asserts! (is-none existing) err-already-registered)
    (asserts! (> (len name) u0) err-invalid-input)
    (asserts! (> (len location) u0) err-invalid-input)
    (map-set households
      { id: household-id }
      {
        address: tx-sender,
        name: name,
        location: location,
        registration-date: block-height,
        total-rewards: u0,
        total-submissions: u0,
        active: true
      }
    )
    (map-set household-by-address
      { address: tx-sender }
      { id: household-id }
    )
    (var-set household-nonce household-id)
    (ok household-id)
  )
)

;; Submit recycling for verification
(define-public (submit-recycling (category (string-ascii 20)) (weight uint) (quality uint))
  (let
    (
      (submission-id (+ (var-get submission-nonce) u1))
      (household-mapping (unwrap! (map-get? household-by-address { address: tx-sender }) err-not-found))
      (household-id (get id household-mapping))
      (household (unwrap! (map-get? households { id: household-id }) err-not-found))
    )
    (asserts! (get active household) err-not-authorized)
    (asserts! (> weight u0) err-invalid-input)
    (asserts! (<= quality u100) err-invalid-input)
    (asserts! (is-valid-category category) err-invalid-category)
    (map-set submissions
      { id: submission-id }
      {
        household-id: household-id,
        submission-date: block-height,
        waste-category: category,
        weight-kg: weight,
        quality-score: quality,
        verified: false,
        verified-by: none,
        verification-date: none,
        reward-amount: u0
      }
    )
    (var-set submission-nonce submission-id)
    (ok submission-id)
  )
)

;; Verify recycling submission and distribute rewards
(define-public (verify-submission (submission-id uint))
  (let
    (
      (submission (unwrap! (map-get? submissions { id: submission-id }) err-not-found))
      (agent (unwrap! (map-get? collection-agents { agent: tx-sender }) err-not-authorized))
      (household (unwrap! (map-get? households { id: (get household-id submission) }) err-not-found))
      (base-reward (calculate-reward (get waste-category submission) (get weight-kg submission)))
      (quality-multiplier (/ (get quality-score submission) u100))
      (final-reward (/ (* base-reward (get quality-score submission)) u100))
    )
    (asserts! (get authorized agent) err-not-authorized)
    (asserts! (not (get verified submission)) err-already-verified)
    (map-set submissions
      { id: submission-id }
      (merge submission {
        verified: true,
        verified-by: (some tx-sender),
        verification-date: (some block-height),
        reward-amount: final-reward
      })
    )
    (map-set households
      { id: (get household-id submission) }
      (merge household {
        total-rewards: (+ (get total-rewards household) final-reward),
        total-submissions: (+ (get total-submissions household) u1)
      })
    )
    (update-category-stats (get household-id submission) (get waste-category submission) (get weight-kg submission))
    (update-global-stats (get waste-category submission) (get weight-kg submission))
    (map-set collection-agents
      { agent: tx-sender }
      (merge agent { verifications-count: (+ (get verifications-count agent) u1) })
    )
    (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) final-reward))
    (var-set total-waste-collected (+ (var-get total-waste-collected) (get weight-kg submission)))
    (ok final-reward)
  )
)

;; Authorize a collection agent
(define-public (authorize-agent (agent principal) (region (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (map-set collection-agents
      { agent: agent }
      {
        authorized: true,
        region: region,
        verifications-count: u0
      }
    )
    (ok true)
  )
)

;; Revoke agent authorization
(define-public (revoke-agent (agent principal))
  (let
    (
      (agent-data (unwrap! (map-get? collection-agents { agent: agent }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (map-set collection-agents
      { agent: agent }
      (merge agent-data { authorized: false })
    )
    (ok true)
  )
)

;; Set reward tier
(define-public (set-reward-tier (tier uint) (name (string-ascii 50)) (min-subs uint) (bonus-pct uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (asserts! (<= bonus-pct u100) err-invalid-input)
    (map-set reward-tiers
      { tier: tier }
      {
        name: name,
        min-submissions: min-subs,
        bonus-percentage: bonus-pct
      }
    )
    (ok true)
  )
)

;; Update household status
(define-public (update-household-status (household-id uint) (active bool))
  (let
    (
      (household (unwrap! (map-get? households { id: household-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
    (map-set households
      { id: household-id }
      (merge household { active: active })
    )
    (ok true)
  )
)

;; Private functions

;; Calculate base reward based on category and weight
(define-private (calculate-reward (category (string-ascii 20)) (weight uint))
  (if (is-eq category "plastic")
    (* weight reward-plastic)
    (if (is-eq category "paper")
      (* weight reward-paper)
      (if (is-eq category "glass")
        (* weight reward-glass)
        (if (is-eq category "metal")
          (* weight reward-metal)
          (if (is-eq category "organic")
            (* weight reward-organic)
            u0
          )
        )
      )
    )
  )
)

;; Validate waste category
(define-private (is-valid-category (category (string-ascii 20)))
  (or
    (is-eq category "plastic")
    (or
      (is-eq category "paper")
      (or
        (is-eq category "glass")
        (or
          (is-eq category "metal")
          (is-eq category "organic")
        )
      )
    )
  )
)

;; Update category statistics for household
(define-private (update-category-stats (household-id uint) (category (string-ascii 20)) (weight uint))
  (let
    (
      (existing (map-get? category-stats { household-id: household-id, category: category }))
    )
    (match existing
      stats
      (map-set category-stats
        { household-id: household-id, category: category }
        {
          total-weight: (+ (get total-weight stats) weight),
          submission-count: (+ (get submission-count stats) u1),
          last-submission: block-height
        }
      )
      (map-set category-stats
        { household-id: household-id, category: category }
        {
          total-weight: weight,
          submission-count: u1,
          last-submission: block-height
        }
      )
    )
  )
)

;; Update global statistics
(define-private (update-global-stats (category (string-ascii 20)) (weight uint))
  (let
    (
      (existing (map-get? global-category-stats { category: category }))
    )
    (match existing
      stats
      (map-set global-category-stats
        { category: category }
        {
          total-weight: (+ (get total-weight stats) weight),
          total-submissions: (+ (get total-submissions stats) u1)
        }
      )
      (map-set global-category-stats
        { category: category }
        {
          total-weight: weight,
          total-submissions: u1
        }
      )
    )
  )
)

;; Read-only functions

;; Get household details by ID
(define-read-only (get-household (id uint))
  (map-get? households { id: id })
)

;; Get household ID by address
(define-read-only (get-household-by-address (address principal))
  (map-get? household-by-address { address: address })
)

;; Get submission details
(define-read-only (get-submission (id uint))
  (map-get? submissions { id: id })
)

;; Get category stats for household
(define-read-only (get-category-stats (household-id uint) (category (string-ascii 20)))
  (map-get? category-stats { household-id: household-id, category: category })
)

;; Get global category stats
(define-read-only (get-global-category-stats (category (string-ascii 20)))
  (map-get? global-category-stats { category: category })
)

;; Check if agent is authorized
(define-read-only (is-authorized-agent (agent principal))
  (match (map-get? collection-agents { agent: agent })
    agent-data (get authorized agent-data)
    false
  )
)

;; Get agent details
(define-read-only (get-agent (agent principal))
  (map-get? collection-agents { agent: agent })
)

;; Get reward tier
(define-read-only (get-reward-tier (tier uint))
  (map-get? reward-tiers { tier: tier })
)

;; Get total rewards distributed
(define-read-only (get-total-rewards-distributed)
  (ok (var-get total-rewards-distributed))
)

;; Get total waste collected
(define-read-only (get-total-waste-collected)
  (ok (var-get total-waste-collected))
)

;; Get total households
(define-read-only (get-household-count)
  (ok (var-get household-nonce))
)

;; Get total submissions
(define-read-only (get-submission-count)
  (ok (var-get submission-nonce))
)


;; title: recycling-reward-manager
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

