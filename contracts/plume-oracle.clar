;; Plume Oracle Contract
;; In-situ salinity and toxicity bioassays near outfalls

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-sensor-not-found (err u102))
(define-constant err-invalid-reading (err u103))
(define-constant err-threshold-exceeded (err u104))
(define-constant err-already-certified (err u105))
(define-constant err-sensor-inactive (err u106))

;; Salinity thresholds in parts per thousand (ppt)
(define-constant max-safe-salinity u42)
(define-constant baseline-salinity u35)

;; Toxicity thresholds (LC50 values, lower is more toxic)
(define-constant min-safe-lc50 u50)

;; Data Variables
(define-data-var sensor-id-nonce uint u0)
(define-data-var reading-id-nonce uint u0)
(define-data-var certification-id-nonce uint u0)

;; Data Maps

;; Sensor Registry
(define-map sensors
    { sensor-id: uint }
    {
        operator: principal,
        location-lat: int,
        location-long: int,
        installation-date: uint,
        active: bool,
        certification-status: bool
    }
)

;; Environmental Readings
(define-map readings
    { reading-id: uint }
    {
        sensor-id: uint,
        timestamp: uint,
        salinity-ppt: uint,
        toxicity-lc50: uint,
        temperature-celsius: int,
        ph-level: uint,
        measured-by: principal,
        validated: bool
    }
)

;; Impact Certifications
(define-map certifications
    { certification-id: uint }
    {
        facility: principal,
        reading-id: uint,
        impact-reduction: uint,
        salinity-deviation: int,
        toxicity-score: uint,
        issue-date: uint,
        valid-until: uint,
        status: (string-ascii 20)
    }
)

;; Authorized Validators
(define-map authorized-validators
    { validator: principal }
    { authorized: bool, added-at: uint }
)

;; Sensor Authorization
(define-map sensor-operators
    { operator: principal }
    { authorized: bool }
)

;; Public Functions

;; Register a new environmental sensor
(define-public (register-sensor (location-lat int) (location-long int))
    (let
        (
            (new-sensor-id (+ (var-get sensor-id-nonce) u1))
        )
        (asserts! (is-authorized-operator tx-sender) err-not-authorized)
        (map-set sensors
            { sensor-id: new-sensor-id }
            {
                operator: tx-sender,
                location-lat: location-lat,
                location-long: location-long,
                installation-date: stacks-block-height,
                active: true,
                certification-status: false
            }
        )
        (var-set sensor-id-nonce new-sensor-id)
        (ok new-sensor-id)
    )
)

;; Submit environmental reading
(define-public (submit-reading 
    (sensor-id uint)
    (salinity-ppt uint)
    (toxicity-lc50 uint)
    (temperature-celsius int)
    (ph-level uint))
    (let
        (
            (new-reading-id (+ (var-get reading-id-nonce) u1))
            (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
        )
        (asserts! (get active sensor-data) err-sensor-inactive)
        (asserts! (is-eq (get operator sensor-data) tx-sender) err-not-authorized)
        (asserts! (> salinity-ppt u0) err-invalid-reading)
        (asserts! (> toxicity-lc50 u0) err-invalid-reading)
        
        (map-set readings
            { reading-id: new-reading-id }
            {
                sensor-id: sensor-id,
                timestamp: stacks-block-height,
                salinity-ppt: salinity-ppt,
                toxicity-lc50: toxicity-lc50,
                temperature-celsius: temperature-celsius,
                ph-level: ph-level,
                measured-by: tx-sender,
                validated: false
            }
        )
        (var-set reading-id-nonce new-reading-id)
        (ok new-reading-id)
    )
)

;; Validate a reading (for authorized validators)
(define-public (validate-reading (reading-id uint))
    (let
        (
            (reading-data (unwrap! (map-get? readings { reading-id: reading-id }) err-invalid-reading))
        )
        (asserts! (is-authorized-validator tx-sender) err-not-authorized)
        (map-set readings
            { reading-id: reading-id }
            (merge reading-data { validated: true })
        )
        (ok true)
    )
)

;; Issue impact certification based on validated readings
(define-public (issue-certification 
    (facility principal)
    (reading-id uint)
    (validity-period uint))
    (let
        (
            (reading-data (unwrap! (map-get? readings { reading-id: reading-id }) err-invalid-reading))
            (new-cert-id (+ (var-get certification-id-nonce) u1))
            (salinity-dev (calculate-salinity-deviation (get salinity-ppt reading-data)))
            (toxicity-score (calculate-toxicity-score (get toxicity-lc50 reading-data)))
            (impact-reduction (calculate-impact-reduction salinity-dev toxicity-score))
        )
        (asserts! (is-authorized-validator tx-sender) err-not-authorized)
        (asserts! (get validated reading-data) err-invalid-reading)
        
        (map-set certifications
            { certification-id: new-cert-id }
            {
                facility: facility,
                reading-id: reading-id,
                impact-reduction: impact-reduction,
                salinity-deviation: salinity-dev,
                toxicity-score: toxicity-score,
                issue-date: stacks-block-height,
                valid-until: (+ stacks-block-height validity-period),
                status: "active"
            }
        )
        (var-set certification-id-nonce new-cert-id)
        (ok new-cert-id)
    )
)

;; Revoke certification
(define-public (revoke-certification (certification-id uint))
    (let
        (
            (cert-data (unwrap! (map-get? certifications { certification-id: certification-id }) err-invalid-reading))
        )
        (asserts! (is-authorized-validator tx-sender) err-not-authorized)
        (map-set certifications
            { certification-id: certification-id }
            (merge cert-data { status: "revoked" })
        )
        (ok true)
    )
)

;; Admin Functions

;; Authorize a validator
(define-public (authorize-validator (validator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-validators
            { validator: validator }
            { authorized: true, added-at: stacks-block-height }
        )
        (ok true)
    )
)

;; Authorize sensor operator
(define-public (authorize-operator (operator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set sensor-operators
            { operator: operator }
            { authorized: true }
        )
        (ok true)
    )
)

;; Deactivate sensor
(define-public (deactivate-sensor (sensor-id uint))
    (let
        (
            (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get operator sensor-data))) err-not-authorized)
        (map-set sensors
            { sensor-id: sensor-id }
            (merge sensor-data { active: false })
        )
        (ok true)
    )
)

;; Read-only Functions

;; Get sensor details
(define-read-only (get-sensor (sensor-id uint))
    (map-get? sensors { sensor-id: sensor-id })
)

;; Get reading details
(define-read-only (get-reading (reading-id uint))
    (map-get? readings { reading-id: reading-id })
)

;; Get certification details
(define-read-only (get-certification (certification-id uint))
    (map-get? certifications { certification-id: certification-id })
)

;; Check if validator is authorized
(define-read-only (is-authorized-validator (validator principal))
    (default-to false (get authorized (map-get? authorized-validators { validator: validator })))
)

;; Check if operator is authorized
(define-read-only (is-authorized-operator (operator principal))
    (default-to false (get authorized (map-get? sensor-operators { operator: operator })))
)

;; Get current sensor count
(define-read-only (get-sensor-count)
    (ok (var-get sensor-id-nonce))
)

;; Get current reading count
(define-read-only (get-reading-count)
    (ok (var-get reading-id-nonce))
)

;; Get current certification count
(define-read-only (get-certification-count)
    (ok (var-get certification-id-nonce))
)

;; Check if certification is valid
(define-read-only (is-certification-valid (certification-id uint))
    (match (map-get? certifications { certification-id: certification-id })
        cert-data (ok (and 
            (is-eq (get status cert-data) "active")
            (< stacks-block-height (get valid-until cert-data))
        ))
        (ok false)
    )
)

;; Private Functions

;; Calculate salinity deviation from baseline
(define-private (calculate-salinity-deviation (salinity-ppt uint))
    (if (> salinity-ppt baseline-salinity)
        (to-int (- salinity-ppt baseline-salinity))
        (- (to-int baseline-salinity) (to-int salinity-ppt))
    )
)

;; Calculate toxicity score (higher is better)
(define-private (calculate-toxicity-score (lc50 uint))
    (if (>= lc50 min-safe-lc50)
        u100
        (/ (* lc50 u100) min-safe-lc50)
    )
)

;; Calculate total impact reduction score
(define-private (calculate-impact-reduction (salinity-dev int) (toxicity-score uint))
    (let
        (
            (salinity-impact (if (< salinity-dev 0) 
                (to-uint (- 0 salinity-dev))
                u0))
        )
        (+ (* salinity-impact u10) toxicity-score)
    )
)

