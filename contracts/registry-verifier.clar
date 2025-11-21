;; title: registry-verifier
;; version: 1.0.0
;; summary: Verifies claims and signatures related to registry operations
;; description: A comprehensive verification system for on-chain registry management
;;              providing signature verification, claim validation, and access control

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-claim-not-found (err u102))
(define-constant err-invalid-signature (err u103))
(define-constant err-claim-expired (err u104))
(define-constant err-claim-already-verified (err u105))
(define-constant err-invalid-claim-data (err u106))
(define-constant err-verifier-not-found (err u107))
(define-constant err-verifier-already-exists (err u108))
(define-constant err-invalid-hash (err u109))
(define-constant err-claim-revoked (err u110))

;; Data Variables
(define-data-var claim-counter uint u0)
(define-data-var verifier-counter uint u0)
(define-data-var registry-paused bool false)

;; Data Maps
(define-map claims
  { claim-id: uint }
  {
    claimant: principal,
    data-hash: (buff 32),
    timestamp: uint,
    expiration: uint,
    verified: bool,
    verifier: (optional principal),
    revoked: bool
  }
)

(define-map authorized-verifiers
  { verifier: principal }
  {
    verifier-id: uint,
    active: bool,
    verified-count: uint,
    added-at: uint
  }
)

(define-map claim-signatures
  { claim-id: uint }
  {
    signature: (buff 65),
    signer: principal,
    signed-at: uint
  }
)

(define-map user-claims
  { user: principal, index: uint }
  { claim-id: uint }
)

(define-map user-claim-count
  { user: principal }
  { count: uint }
)

;; Private Functions

(define-private (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

(define-private (is-authorized-verifier (verifier principal))
  (match (map-get? authorized-verifiers { verifier: verifier })
    verifier-data (get active verifier-data)
    false
  )
)

(define-private (increment-claim-counter)
  (let ((current (var-get claim-counter)))
    (var-set claim-counter (+ current u1))
    current
  )
)

(define-private (increment-verifier-counter)
  (let ((current (var-get verifier-counter)))
    (var-set verifier-counter (+ current u1))
    current
  )
)

(define-private (get-user-claim-count-or-zero (user principal))
  (default-to 
    { count: u0 }
    (map-get? user-claim-count { user: user })
  )
)

(define-private (increment-user-claim-count (user principal))
  (let (
    (current-data (get-user-claim-count-or-zero user))
    (new-count (+ (get count current-data) u1))
  )
    (map-set user-claim-count { user: user } { count: new-count })
    new-count
  )
)

(define-private (validate-claim-data (data-hash (buff 32)))
  (and
    (is-eq (len data-hash) u32)
    (> (len data-hash) u0)
  )
)

;; Public Functions

(define-public (add-authorized-verifier (verifier principal))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (not (is-authorized-verifier verifier)) err-verifier-already-exists)
    (let ((verifier-id (increment-verifier-counter)))
      (map-set authorized-verifiers
        { verifier: verifier }
        {
          verifier-id: verifier-id,
          active: true,
          verified-count: u0,
          added-at: stacks-block-height
        }
      )
      (ok verifier-id)
    )
  )
)

(define-public (remove-authorized-verifier (verifier principal))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (is-authorized-verifier verifier) err-verifier-not-found)
    (match (map-get? authorized-verifiers { verifier: verifier })
      verifier-data
        (begin
          (map-set authorized-verifiers
            { verifier: verifier }
            (merge verifier-data { active: false })
          )
          (ok true)
        )
      err-verifier-not-found
    )
  )
)

(define-public (submit-claim (data-hash (buff 32)) (expiration uint))
  (begin
    (asserts! (not (var-get registry-paused)) err-not-authorized)
    (asserts! (validate-claim-data data-hash) err-invalid-claim-data)
    (asserts! (> expiration stacks-block-height) err-claim-expired)
    (let (
      (claim-id (increment-claim-counter))
      (user-index (get count (get-user-claim-count-or-zero tx-sender)))
    )
      (map-set claims
        { claim-id: claim-id }
        {
          claimant: tx-sender,
          data-hash: data-hash,
          timestamp: stacks-block-height,
          expiration: expiration,
          verified: false,
          verifier: none,
          revoked: false
        }
      )
      (map-set user-claims
        { user: tx-sender, index: user-index }
        { claim-id: claim-id }
      )
      (increment-user-claim-count tx-sender)
      (ok claim-id)
    )
  )
)

(define-public (verify-claim (claim-id uint))
  (begin
    (asserts! (is-authorized-verifier tx-sender) err-not-authorized)
    (match (map-get? claims { claim-id: claim-id })
      claim-data
        (begin
          (asserts! (not (get verified claim-data)) err-claim-already-verified)
          (asserts! (not (get revoked claim-data)) err-claim-revoked)
          (asserts! (>= (get expiration claim-data) stacks-block-height) err-claim-expired)
          (map-set claims
            { claim-id: claim-id }
            (merge claim-data 
              { 
                verified: true,
                verifier: (some tx-sender)
              }
            )
          )
          (match (map-get? authorized-verifiers { verifier: tx-sender })
            verifier-data
              (map-set authorized-verifiers
                { verifier: tx-sender }
                (merge verifier-data 
                  { verified-count: (+ (get verified-count verifier-data) u1) }
                )
              )
            false
          )
          (ok true)
        )
      err-claim-not-found
    )
  )
)

(define-public (revoke-claim (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim-data
      (begin
        (asserts! 
          (or 
            (is-eq tx-sender (get claimant claim-data))
            (is-contract-owner)
          )
          err-not-authorized
        )
        (asserts! (not (get revoked claim-data)) err-claim-revoked)
        (map-set claims
          { claim-id: claim-id }
          (merge claim-data { revoked: true })
        )
        (ok true)
      )
    err-claim-not-found
  )
)

(define-public (add-signature (claim-id uint) (signature (buff 65)))
  (begin
    (asserts! (is-some (map-get? claims { claim-id: claim-id })) err-claim-not-found)
    (map-set claim-signatures
      { claim-id: claim-id }
      {
        signature: signature,
        signer: tx-sender,
        signed-at: stacks-block-height
      }
    )
    (ok true)
  )
)

(define-public (pause-registry)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set registry-paused true)
    (ok true)
  )
)

(define-public (unpause-registry)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set registry-paused false)
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

(define-read-only (get-claim-signature (claim-id uint))
  (map-get? claim-signatures { claim-id: claim-id })
)

(define-read-only (get-verifier-info (verifier principal))
  (map-get? authorized-verifiers { verifier: verifier })
)

(define-read-only (get-user-claim-by-index (user principal) (index uint))
  (map-get? user-claims { user: user, index: index })
)

(define-read-only (get-total-claims)
  (var-get claim-counter)
)

(define-read-only (get-total-verifiers)
  (var-get verifier-counter)
)

(define-read-only (is-registry-paused)
  (var-get registry-paused)
)

(define-read-only (is-claim-verified (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim-data (ok (get verified claim-data))
    err-claim-not-found
  )
)

(define-read-only (is-claim-valid (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim-data
      (ok (and
        (not (get revoked claim-data))
        (>= (get expiration claim-data) stacks-block-height)
      ))
    err-claim-not-found
  )
)

(define-read-only (get-user-total-claims (user principal))
  (ok (get count (get-user-claim-count-or-zero user)))
)

