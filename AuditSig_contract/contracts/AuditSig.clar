;; AuditSig
;; Scores smart-contract developer output on code quality,
;; vulnerability surface, and post-deploy incident rates.
;;
;; Scoring dimensions (each 0-100):
;;   code-quality      - style, documentation, test-coverage signal
;;   vuln-surface      - attack surface / known vulnerability categories
;;   incident-score    - post-deploy incidents logged against the developer
;;
;; Composite score (weighted average):
;;   composite = (code-quality * wq + vuln-surface * wv + incident-score * wi) / 100
;;   Default weights: wq=40, wv=40, wi=20  (must always sum to 100)
;;
;; Roles:
;;   contract-owner  - register/deactivate auditors, update weights
;;   auditor         - submit assessments and report/resolve incidents
;;   developer       - any principal that has been audited

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER          (err u100))
(define-constant ERR-NOT-AUDITOR        (err u101))
(define-constant ERR-ALREADY-AUDITOR    (err u102))
(define-constant ERR-AUDITOR-NOT-FOUND  (err u103))
(define-constant ERR-INVALID-SCORE      (err u104))
(define-constant ERR-RECORD-NOT-FOUND   (err u105))
(define-constant ERR-INVALID-WEIGHT     (err u106))
(define-constant ERR-INCIDENT-NOT-FOUND (err u107))
(define-constant ERR-ALREADY-RESOLVED   (err u108))
(define-constant ERR-UNAUTHORIZED       (err u109))

(define-constant MAX-SCORE u100)

;; ---------------------------------------------------------------------------
;; Data vars
;; ---------------------------------------------------------------------------

;; Scoring weights - must sum to 100
(define-data-var weight-code-quality uint u40)
(define-data-var weight-vuln-surface  uint u40)
(define-data-var weight-incident-rate uint u20)

;; Global counters
(define-data-var next-incident-id uint u1)
(define-data-var total-audits     uint u0)

;; ---------------------------------------------------------------------------
;; Data maps
;; ---------------------------------------------------------------------------

;; Registered auditors
(define-map auditors
  { auditor: principal }
  {
    active:         bool,
    registered-at:  uint,
    name:           (string-ascii 64)
  }
)

;; Canonical audit record per developer (updated on every new assessment)
(define-map audit-records
  { developer: principal }
  {
    code-quality:   uint,
    vuln-surface:   uint,
    incident-score: uint,
    composite:      uint,
    auditor:        principal,
    audit-count:    uint,
    last-updated:   uint
  }
)

;; Granular per-{developer, auditor} assessment history
(define-map auditor-assessments
  { developer: principal, auditor: principal }
  {
    code-quality:   uint,
    vuln-surface:   uint,
    incident-score: uint,
    composite:      uint,
    submitted-at:   uint,
    notes:          (string-ascii 256)
  }
)

;; Post-deploy incident registry
(define-map incidents
  { incident-id: uint }
  {
    developer:   principal,
    reporter:    principal,
    severity:    uint,          ;; 1 (low) - 5 (catastrophic)
    description: (string-ascii 256),
    reported-at: uint,
    resolved:    bool,
    resolved-at: uint
  }
)

;; Running incident counters per developer
(define-map developer-incident-counts
  { developer: principal }
  { open: uint, resolved: uint, total: uint }
)

;; ---------------------------------------------------------------------------
;; Private helpers
;; ---------------------------------------------------------------------------

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-active-auditor (who principal))
  (match (map-get? auditors { auditor: who })
    entry (get active entry)
    false
  )
)

;; Weighted composite from component scores and current weight vars
(define-private (compute-composite (cq uint) (vs uint) (ir uint))
  (let (
    (wq (var-get weight-code-quality))
    (wv (var-get weight-vuln-surface))
    (wi (var-get weight-incident-rate))
  )
    (/ (+ (* cq wq) (* vs wv) (* ir wi)) u100)
  )
)

;; Auto-derive incident score from open/total counts.
;; Each open incident penalises 15 points; each total incident penalises 3.
;; Score is clamped to [0, 100].
(define-private (derive-incident-score (open uint) (total uint))
  (let (
    (penalty (+ (* open u15) (* total u3)))
  )
    (if (>= penalty u100) u0 (- u100 penalty))
  )
)

;; ---------------------------------------------------------------------------
;; Auditor management  (owner only)
;; ---------------------------------------------------------------------------

(define-public (register-auditor (auditor principal) (name (string-ascii 64)))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-none (map-get? auditors { auditor: auditor })) ERR-ALREADY-AUDITOR)
    (map-set auditors
      { auditor: auditor }
      { active: true, registered-at: stacks-block-height, name: name }
    )
    (ok true)
  )
)

(define-public (deactivate-auditor (auditor principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (let (
      (entry (unwrap! (map-get? auditors { auditor: auditor }) ERR-AUDITOR-NOT-FOUND))
    )
      (map-set auditors
        { auditor: auditor }
        (merge entry { active: false })
      )
      (ok true)
    )
  )
)

(define-public (reactivate-auditor (auditor principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (let (
      (entry (unwrap! (map-get? auditors { auditor: auditor }) ERR-AUDITOR-NOT-FOUND))
    )
      (map-set auditors
        { auditor: auditor }
        (merge entry { active: true })
      )
      (ok true)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Weight management  (owner only)
;; ---------------------------------------------------------------------------

;; wq + wv + wi must equal exactly 100
(define-public (update-weights (wq uint) (wv uint) (wi uint))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-eq (+ wq (+ wv wi)) u100) ERR-INVALID-WEIGHT)
    (var-set weight-code-quality wq)
    (var-set weight-vuln-surface  wv)
    (var-set weight-incident-rate wi)
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Audit submission  (active auditors only)
;; ---------------------------------------------------------------------------

;; Submit or update a developer assessment.
;; All score params are 0-100 where higher is always better.
;; Pass (none) for incident-score-override to let the contract auto-derive it
;; from logged incidents; pass (some <n>) to supply a manual value.
(define-public (submit-assessment
    (developer              principal)
    (code-quality           uint)
    (vuln-surface           uint)
    (incident-score-override (optional uint))
    (notes                  (string-ascii 256))
  )
  (begin
    (asserts! (is-active-auditor tx-sender) ERR-NOT-AUDITOR)
    (asserts! (<= code-quality MAX-SCORE) ERR-INVALID-SCORE)
    (asserts! (<= vuln-surface MAX-SCORE) ERR-INVALID-SCORE)

    (let (
      (inc-counts
        (default-to { open: u0, resolved: u0, total: u0 }
          (map-get? developer-incident-counts { developer: developer })))
      (auto-inc-score
        (derive-incident-score (get open inc-counts) (get total inc-counts)))
      (final-inc-score
        (match incident-score-override
          ov (begin (asserts! (<= ov MAX-SCORE) ERR-INVALID-SCORE) ov)
          auto-inc-score
        )
      )
      (composite (compute-composite code-quality vuln-surface final-inc-score))
    )
      ;; Store the auditor-specific record
      (map-set auditor-assessments
        { developer: developer, auditor: tx-sender }
        {
          code-quality:   code-quality,
          vuln-surface:   vuln-surface,
          incident-score: final-inc-score,
          composite:      composite,
          submitted-at:   stacks-block-height,
          notes:          notes
        }
      )

      ;; Update canonical record (last-write wins; audit-count accumulates)
      (let (
        (prev-count
          (match (map-get? audit-records { developer: developer })
            rec (get audit-count rec)
            u0
          )
        )
      )
        (map-set audit-records
          { developer: developer }
          {
            code-quality:   code-quality,
            vuln-surface:   vuln-surface,
            incident-score: final-inc-score,
            composite:      composite,
            auditor:        tx-sender,
            audit-count:    (+ prev-count u1),
            last-updated:   stacks-block-height
          }
        )
      )

      (var-set total-audits (+ (var-get total-audits) u1))
      (ok composite)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Incident management  (active auditors + owner for resolving)
;; ---------------------------------------------------------------------------

;; Report a post-deploy incident against a developer.
;; severity: 1 = low, 2 = medium, 3 = high, 4 = critical, 5 = catastrophic
(define-public (report-incident
    (developer   principal)
    (severity    uint)
    (description (string-ascii 256))
  )
  (begin
    (asserts! (is-active-auditor tx-sender) ERR-NOT-AUDITOR)
    (asserts! (and (>= severity u1) (<= severity u5)) ERR-INVALID-SCORE)

    (let (
      (id (var-get next-incident-id))
      (existing
        (default-to { open: u0, resolved: u0, total: u0 }
          (map-get? developer-incident-counts { developer: developer })))
    )
      (map-set incidents
        { incident-id: id }
        {
          developer:   developer,
          reporter:    tx-sender,
          severity:    severity,
          description: description,
          reported-at: stacks-block-height,
          resolved:    false,
          resolved-at: u0
        }
      )

      (map-set developer-incident-counts
        { developer: developer }
        {
          open:     (+ (get open existing) u1),
          resolved: (get resolved existing),
          total:    (+ (get total existing) u1)
        }
      )

      (var-set next-incident-id (+ id u1))
      (ok id)
    )
  )
)

;; Resolve an incident. Only the original reporter or the contract owner may do this.
(define-public (resolve-incident (incident-id uint))
  (let (
    (entry (unwrap! (map-get? incidents { incident-id: incident-id }) ERR-INCIDENT-NOT-FOUND))
  )
    (asserts! (not (get resolved entry)) ERR-ALREADY-RESOLVED)
    (asserts!
      (or (is-owner) (is-eq tx-sender (get reporter entry)))
      ERR-UNAUTHORIZED
    )

    (let (
      (dev    (get developer entry))
      (counts
        (default-to { open: u0, resolved: u0, total: u0 }
          (map-get? developer-incident-counts { developer: dev })))
    )
      (map-set incidents
        { incident-id: incident-id }
        (merge entry { resolved: true, resolved-at: stacks-block-height })
      )

      (map-set developer-incident-counts
        { developer: dev }
        (merge counts {
          open:     (if (> (get open counts) u0) (- (get open counts) u1) u0),
          resolved: (+ (get resolved counts) u1)
        })
      )

      (ok true)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Read-only queries
;; ---------------------------------------------------------------------------

;; Full canonical audit record for a developer
(define-read-only (get-audit-record (developer principal))
  (map-get? audit-records { developer: developer })
)

;; Assessment submitted by a specific auditor for a developer
(define-read-only (get-auditor-assessment (developer principal) (auditor principal))
  (map-get? auditor-assessments { developer: developer, auditor: auditor })
)

;; Just the composite score (none if never audited)
(define-read-only (get-composite-score (developer principal))
  (match (map-get? audit-records { developer: developer })
    rec  (some (get composite rec))
    none
  )
)

;; Incident record by ID
(define-read-only (get-incident (incident-id uint))
  (map-get? incidents { incident-id: incident-id })
)

;; Incident summary counts for a developer
(define-read-only (get-developer-incident-counts (developer principal))
  (default-to { open: u0, resolved: u0, total: u0 }
    (map-get? developer-incident-counts { developer: developer })
  )
)

;; Auditor registration info
(define-read-only (get-auditor-info (auditor principal))
  (map-get? auditors { auditor: auditor })
)

;; Current scoring weights
(define-read-only (get-current-weights)
  {
    code-quality:  (var-get weight-code-quality),
    vuln-surface:  (var-get weight-vuln-surface),
    incident-rate: (var-get weight-incident-rate)
  }
)

;; Total number of assessments ever submitted
(define-read-only (get-total-audits)
  (var-get total-audits)
)

;; Next incident ID (also equals total incidents reported + 1)
(define-read-only (get-next-incident-id)
  (var-get next-incident-id)
)

;; Preview composite for arbitrary scores without writing state
(define-read-only (preview-composite (cq uint) (vs uint) (ir uint))
  (if (and (<= cq MAX-SCORE) (<= vs MAX-SCORE) (<= ir MAX-SCORE))
    (ok (compute-composite cq vs ir))
    ERR-INVALID-SCORE
  )
)

;; On-chain derived incident score for a developer based on logged incidents
(define-read-only (get-derived-incident-score (developer principal))
  (let (
    (counts
      (default-to { open: u0, resolved: u0, total: u0 }
        (map-get? developer-incident-counts { developer: developer })))
  )
    (derive-incident-score (get open counts) (get total counts))
  )
)
