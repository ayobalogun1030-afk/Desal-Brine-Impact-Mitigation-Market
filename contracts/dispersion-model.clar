;; Dispersion Model Contract
;; Hydrodynamic mixing and background salinity adjustment

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-authorized (err u201))
(define-constant err-invalid-parameters (err u202))
(define-constant err-model-not-found (err u203))
(define-constant err-simulation-failed (err u204))
(define-constant err-invalid-zone (err u205))

;; Hydrodynamic constants
(define-constant diffusion-coefficient u100) ;; m^2/s scaled by 100
(define-constant default-current-velocity u50) ;; cm/s
(define-constant max-mixing-distance u5000) ;; meters
(define-constant baseline-ocean-salinity u35000) ;; mg/L (35 ppt)

;; Data Variables
(define-data-var model-id-nonce uint u0)
(define-data-var simulation-id-nonce uint u0)
(define-data-var zone-id-nonce uint u0)

;; Data Maps

;; Dispersion Models
(define-map dispersion-models
    { model-id: uint }
    {
        facility: principal,
        discharge-rate: uint,
        brine-concentration: uint,
        outfall-depth: uint,
        location-lat: int,
        location-long: int,
        created-at: uint,
        active: bool
    }
)

;; Ocean Conditions
(define-map ocean-conditions
    { location-lat: int, location-long: int, timestamp: uint }
    {
        current-velocity: uint,
        current-direction: uint,
        temperature: int,
        background-salinity: uint,
        depth: uint,
        recorded-by: principal
    }
)

;; Impact Zones
(define-map impact-zones
    { zone-id: uint }
    {
        model-id: uint,
        max-radius: uint,
        salinity-increase: uint,
        affected-volume: uint,
        dilution-factor: uint,
        calculated-at: uint
    }
)

;; Simulation Results
(define-map simulations
    { simulation-id: uint }
    {
        model-id: uint,
        zone-id: uint,
        impact-units: uint,
        mixing-efficiency: uint,
        dispersion-rate: uint,
        compliance-score: uint,
        timestamp: uint,
        validated: bool
    }
)

;; Model Validators
(define-map authorized-modelers
    { modeler: principal }
    { authorized: bool, certification: (string-ascii 50) }
)

;; Public Functions

;; Create a new dispersion model for a facility
(define-public (create-model 
    (discharge-rate uint)
    (brine-concentration uint)
    (outfall-depth uint)
    (location-lat int)
    (location-long int))
    (let
        (
            (new-model-id (+ (var-get model-id-nonce) u1))
        )
        (asserts! (> discharge-rate u0) err-invalid-parameters)
        (asserts! (> brine-concentration u0) err-invalid-parameters)
        (asserts! (> outfall-depth u0) err-invalid-parameters)
        
        (map-set dispersion-models
            { model-id: new-model-id }
            {
                facility: tx-sender,
                discharge-rate: discharge-rate,
                brine-concentration: brine-concentration,
                outfall-depth: outfall-depth,
                location-lat: location-lat,
                location-long: location-long,
                created-at: stacks-block-height,
                active: true
            }
        )
        (var-set model-id-nonce new-model-id)
        (ok new-model-id)
    )
)

;; Record ocean conditions at a location
(define-public (record-ocean-conditions
    (location-lat int)
    (location-long int)
    (current-velocity uint)
    (current-direction uint)
    (temperature int)
    (background-salinity uint)
    (depth uint))
    (begin
        (asserts! (is-authorized-modeler tx-sender) err-not-authorized)
        (map-set ocean-conditions
            { location-lat: location-lat, location-long: location-long, timestamp: stacks-block-height }
            {
                current-velocity: current-velocity,
                current-direction: current-direction,
                temperature: temperature,
                background-salinity: background-salinity,
                depth: depth,
                recorded-by: tx-sender
            }
        )
        (ok true)
    )
)

;; Calculate impact zone for a model
(define-public (calculate-impact-zone (model-id uint))
    (let
        (
            (model-data (unwrap! (map-get? dispersion-models { model-id: model-id }) err-model-not-found))
            (new-zone-id (+ (var-get zone-id-nonce) u1))
            (max-radius (calculate-mixing-radius (get discharge-rate model-data) (get outfall-depth model-data)))
            (dilution (calculate-dilution-factor (get discharge-rate model-data) max-radius))
            (salinity-increase (calculate-salinity-increase (get brine-concentration model-data) dilution))
            (affected-volume (calculate-affected-volume max-radius (get outfall-depth model-data)))
        )
        (asserts! (is-authorized-modeler tx-sender) err-not-authorized)
        (asserts! (get active model-data) err-invalid-parameters)
        
        (map-set impact-zones
            { zone-id: new-zone-id }
            {
                model-id: model-id,
                max-radius: max-radius,
                salinity-increase: salinity-increase,
                affected-volume: affected-volume,
                dilution-factor: dilution,
                calculated-at: stacks-block-height
            }
        )
        (var-set zone-id-nonce new-zone-id)
        (ok new-zone-id)
    )
)

;; Run full dispersion simulation
(define-public (run-simulation (model-id uint) (zone-id uint))
    (let
        (
            (model-data (unwrap! (map-get? dispersion-models { model-id: model-id }) err-model-not-found))
            (zone-data (unwrap! (map-get? impact-zones { zone-id: zone-id }) err-invalid-zone))
            (new-sim-id (+ (var-get simulation-id-nonce) u1))
            (mixing-eff (calculate-mixing-efficiency (get dilution-factor zone-data)))
            (dispersion-rate (calculate-dispersion-rate (get max-radius zone-data)))
            (impact-units (calculate-impact-units (get salinity-increase zone-data) (get affected-volume zone-data)))
            (compliance (calculate-compliance-score (get salinity-increase zone-data)))
        )
        (asserts! (is-authorized-modeler tx-sender) err-not-authorized)
        (asserts! (is-eq (get model-id zone-data) model-id) err-invalid-parameters)
        
        (map-set simulations
            { simulation-id: new-sim-id }
            {
                model-id: model-id,
                zone-id: zone-id,
                impact-units: impact-units,
                mixing-efficiency: mixing-eff,
                dispersion-rate: dispersion-rate,
                compliance-score: compliance,
                timestamp: stacks-block-height,
                validated: false
            }
        )
        (var-set simulation-id-nonce new-sim-id)
        (ok new-sim-id)
    )
)

;; Validate simulation results
(define-public (validate-simulation (simulation-id uint))
    (let
        (
            (sim-data (unwrap! (map-get? simulations { simulation-id: simulation-id }) err-simulation-failed))
        )
        (asserts! (is-authorized-modeler tx-sender) err-not-authorized)
        (map-set simulations
            { simulation-id: simulation-id }
            (merge sim-data { validated: true })
        )
        (ok true)
    )
)

;; Update model status
(define-public (update-model-status (model-id uint) (active bool))
    (let
        (
            (model-data (unwrap! (map-get? dispersion-models { model-id: model-id }) err-model-not-found))
        )
        (asserts! (is-eq (get facility model-data) tx-sender) err-not-authorized)
        (map-set dispersion-models
            { model-id: model-id }
            (merge model-data { active: active })
        )
        (ok true)
    )
)

;; Admin Functions

;; Authorize modeler
(define-public (authorize-modeler (modeler principal) (certification (string-ascii 50)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-modelers
            { modeler: modeler }
            { authorized: true, certification: certification }
        )
        (ok true)
    )
)

;; Revoke modeler authorization
(define-public (revoke-modeler (modeler principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-modelers
            { modeler: modeler }
            { authorized: false, certification: "" }
        )
        (ok true)
    )
)

;; Read-only Functions

;; Get model details
(define-read-only (get-model (model-id uint))
    (map-get? dispersion-models { model-id: model-id })
)

;; Get impact zone details
(define-read-only (get-impact-zone (zone-id uint))
    (map-get? impact-zones { zone-id: zone-id })
)

;; Get simulation results
(define-read-only (get-simulation (simulation-id uint))
    (map-get? simulations { simulation-id: simulation-id })
)

;; Get ocean conditions
(define-read-only (get-ocean-conditions (location-lat int) (location-long int) (timestamp uint))
    (map-get? ocean-conditions { location-lat: location-lat, location-long: location-long, timestamp: timestamp })
)

;; Check if modeler is authorized
(define-read-only (is-authorized-modeler (modeler principal))
    (default-to false (get authorized (map-get? authorized-modelers { modeler: modeler })))
)

;; Get model count
(define-read-only (get-model-count)
    (ok (var-get model-id-nonce))
)

;; Get simulation count
(define-read-only (get-simulation-count)
    (ok (var-get simulation-id-nonce))
)

;; Get zone count
(define-read-only (get-zone-count)
    (ok (var-get zone-id-nonce))
)

;; Private Functions

;; Calculate mixing radius based on discharge and depth
(define-private (calculate-mixing-radius (discharge-rate uint) (outfall-depth uint))
    (let
        (
            (base-radius (/ (* discharge-rate u10) outfall-depth))
        )
        (if (> base-radius max-mixing-distance)
            max-mixing-distance
            base-radius
        )
    )
)

;; Calculate dilution factor
(define-private (calculate-dilution-factor (discharge-rate uint) (radius uint))
    (let
        (
            (volume-factor (/ (* radius radius u314) u100))
        )
        (if (> volume-factor u0)
            (/ volume-factor discharge-rate)
            u1
        )
    )
)

;; Calculate salinity increase in mixing zone
(define-private (calculate-salinity-increase (brine-concentration uint) (dilution uint))
    (if (> dilution u0)
        (/ brine-concentration dilution)
        brine-concentration
    )
)

;; Calculate affected water volume
(define-private (calculate-affected-volume (radius uint) (depth uint))
    (/ (* (* radius radius u314) depth) u100)
)

;; Calculate mixing efficiency percentage
(define-private (calculate-mixing-efficiency (dilution-factor uint))
    (if (> dilution-factor u100)
        u100
        dilution-factor
    )
)

;; Calculate dispersion rate
(define-private (calculate-dispersion-rate (max-radius uint))
    (/ (* diffusion-coefficient u1000) max-radius)
)

;; Calculate impact units from salinity increase and volume
(define-private (calculate-impact-units (salinity-increase uint) (affected-volume uint))
    (/ (* salinity-increase affected-volume) u1000000)
)

;; Calculate compliance score (0-100)
(define-private (calculate-compliance-score (salinity-increase uint))
    (if (<= salinity-increase u7000)
        u100
        (if (<= salinity-increase u10000)
            u75
            (if (<= salinity-increase u15000)
                u50
                u25
            )
        )
    )
)

