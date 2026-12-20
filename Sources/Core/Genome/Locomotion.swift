import Foundation

/// One limb as encoded by the genes (sizes already in world units).
public struct Limb: BitwiseCopyable, Sendable {
    /// Attachment angle relative to the facing direction: 0 = front, ±π/2 = sides, π = rear.
    public var position: Float
    /// Length in world px.
    public var length: Float
    /// Blade / foot width in world px.
    public var width: Float
    /// Strokes per tick at full throttle.
    public var tempo: Float

    public static let zero = Limb(position: 0, length: 0, width: 0, tempo: 0)
}

/// What the body can do in one medium — the arcade physics just uses these numbers.
public struct Motion: BitwiseCopyable, Sendable {
    public var maxSpeed: Float
    /// Max steering force (acceleration × mass).
    public var maxForce: Float
    /// Max turn per tick (radians) the creature can steer with.
    public var turnRate: Float
    /// Built-in yaw at full throttle (radians per tick) from LOPSIDED thrust. Symmetric bodies: 0.
    /// On ground it's strong (the body pivots around its planted limbs → spins almost in place);
    /// in water it's weak (water damps rotation). The brain can steer against it only up to turnRate.
    public var yawBias: Float
    /// Sideways slide at full throttle (px per tick, + = to the right) from lopsided thrust
    /// IN WATER: one fin pushes the body sideways instead of spinning it. 0 on ground (legs grip).
    public var sideDrift: Float
    /// Energy per tick at full throttle (scaled by throttle²).
    public var power: Float

    public static let zero = Motion(maxSpeed: 0, maxForce: 0, turnRate: 0, yawBias: 0, sideDrift: 0, power: 0)
}

/// Locomotion constants. One formula for every medium:
/// - limb tip speed u = length × tempo
/// - push against a FLUID:  F = ρ · blade area · u²   (fast short strokes work; in air ρ≈0 → nothing)
/// - push against GROUND:   F = grip · muscle · mass · reach   (needs legs long enough to reach the ground,
///   at the sides; soft ground needs wide feet). Step speed is limited by stride × cadence, and a long
///   leg can't swing fast (pendulum: max cadence ∝ 1/√length).
/// - power = force × tip speed (fast flapping is expensive)
public enum LOCOMOTION {
    public static let fluidForce: Float = 0.0022
    public static let groundForce: Float = 0.2
    /// Stride length per px of leg.
    public static let stride: Float = 1.2
    /// Max cadence of a leg of length L: pendulumCadence / √L.
    public static let pendulumCadence: Float = 0.45
    /// Body drag per unit of radius.
    public static let bodyDrag: Float = 1
    public static let fluidPower: Float = 0.015
    /// Walking energy per tick per unit of mass × speed.
    public static let groundPower: Float = 0.026
    /// Extra walking energy per tick per leg (moving its own mass).
    public static let legUpkeep: Float = 0.0015
    public static let baseTurn: Float = 0.02
    /// How strongly unbalanced side thrust yaws the body: on ground (pivots) vs in fluid (damped).
    public static let yawGainGround: Float = 1.2
    public static let yawGainFluid: Float = 0.15
    /// On ground, the lopsided part of the push turns the body instead of driving it forward.
    public static let pivotLoss: Float = 0.8
    /// In fluid, the lopsided part of the push slides the body sideways.
    public static let slideGain: Float = 0.6
    public static let turnGain: Float = 0.6
    public static let maxTurn: Float = 0.35
    public static let maxSpeedCap: Float = 3.5
}

public func computeMotion(_ limbs: UnsafePointer<Limb>, _ count: Int, muscle: Float, radius: Float, mass: Float, medium m: Medium) -> Motion {
    typealias L = LOCOMOTION
    var fluidThrust: Float = 0
    var groundThrust: Float = 0
    var strideWeighted: Float = 0
    var torque: Float = 0
    // Signed side thrust, right (+) minus left (−), separately per medium
    var groundRight: Float = 0
    var groundLeft: Float = 0
    var fluidSide: Float = 0
    var power: Float = 0
    var legSupport: Float = 0
    var footArea: Float = 0
    var supportRight: Float = 0
    var supportLeft: Float = 0
    var legCount: Float = 0

    for k in 0 ..< count {
        let limb = limbs[k]
        let u = limb.length * limb.tempo
        let rear = (1 - cos(limb.position)) / 2 // 1 at the rear, 0 at the front
        let sinP = sin(limb.position)
        let side = abs(sinP) // 1 at the sides

        // Fluid: blade pushes the medium
        if m.density > 0 {
            let f = L.fluidForce * m.density * limb.length * limb.width * u * u * muscle
            fluidThrust += f * (0.4 + 0.6 * rear) // a rear tail pushes straight; side paddles row
            torque += f * (0.3 + 0.7 * side)
            fluidSide += f * sinP
            power += f * u * L.fluidPower
        }

        // Ground: legs at the sides/under the body, long enough to reach past the body's edge.
        // First only collect each leg's share of support; legs SHARE the body's weight (below).
        if m.grip > 0 && side > 0.2 {
            // A limb shorter than ~0.6 body radius doesn't reach the ground; full support from ~1.2 radius
            let support = clamp01((limb.length / radius - 0.6) / 0.6) * side
            if support > 0 {
                let cadence = min(limb.tempo, L.pendulumCadence / limb.length.squareRoot())
                let footWide = clamp01(limb.width / (0.5 * limb.length))
                legSupport += support
                footArea += support * (0.3 + footWide)
                strideWeighted += support * L.stride * limb.length * cadence
                if sinP > 0 { supportRight += support } else { supportLeft += support }
                legCount += 1
            }
        }
    }

    // Ground. Legs share the weight: thrust grows with support only up to a full pair, and
    // walking costs ∝ body mass × speed — NOT × number of legs. What more legs DO give:
    // more footing → less sinking in soft ground, and better turning; each leg has a small upkeep.
    if legSupport > 0 {
        let sink = m.softness * exp(-footArea) // more / wider feet → lower pressure per foot
        let grip = m.grip * (1 - sink)
        groundThrust = L.groundForce * grip * muscle * mass * min(legSupport, 2) // a pair is full support
        strideWeighted /= legSupport // → average step speed of the legs
        torque += L.groundForce * grip * muscle * mass * legSupport
        let perSupport = groundThrust / legSupport
        groundRight = supportRight * perSupport
        groundLeft = supportLeft * perSupport
    }

    let drag = max(1e-3, m.drag * radius * L.bodyDrag)
    let vFluid = fluidThrust / drag
    // Ground: the unbalanced share of the push pivots the body instead of moving it on
    let groundImbalance = groundRight - groundLeft
    let lopsided = groundThrust > 0 ? abs(groundImbalance) / groundThrust : 0
    let forwardGround = groundThrust * (1 - L.pivotLoss * lopsided)
    let stepSpeed = groundThrust > 0 ? strideWeighted : 0
    let vGround = groundThrust > 0 ? min(forwardGround / drag, stepSpeed * (1 - L.pivotLoss * lopsided)) : 0
    // Walking energy ∝ mass × speed, plus a little per leg
    if vGround > 0 { power += L.groundPower * mass * vGround + L.legUpkeep * legCount }
    let maxSpeed = min(L.maxSpeedCap, vFluid + vGround)

    return Motion(
        maxSpeed: maxSpeed,
        // Reaching top speed takes ~20 ticks
        maxForce: mass * max(0.002, 0.05 * maxSpeed),
        turnRate: min(L.maxTurn, L.baseTurn + (L.turnGain * torque) / mass),
        // Push on the right side swings the nose left (negative angle on a y-down canvas)
        yawBias: -(L.yawGainGround * groundImbalance + L.yawGainFluid * fluidSide) / mass,
        // Push on the right side shoves the body to the left (water only)
        sideDrift: (-L.slideGain * fluidSide) / drag,
        power: power
    )
}
