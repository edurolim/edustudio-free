import Foundation

enum AutoZoom {
    static let leadIn = 0.3
    static let holdAfter = 2.5
    static let mergeGap = 1.0
    /// A click this close to the end is the one that stopped the recording.
    static let ignoreTail = 0.6

    static func generate(clicks: [Click], duration: Double) -> [Zoom] {
        var zooms: [Zoom] = []
        for click in clicks.sorted(by: { $0.down < $1.down }) where click.down < duration - ignoreTail {
            let start = max(0, click.down - leadIn)
            let end = min(duration, max(click.up, click.down) + holdAfter)
            if var last = zooms.last, start - last.end < mergeGap {
                last.end = max(last.end, end)
                zooms[zooms.count - 1] = last
            } else {
                zooms.append(Zoom(start: start, end: end, targetX: click.x, targetY: click.y))
            }
        }
        return zooms
    }
}

/// How the zoomed view follows the cursor.
enum CameraFollow {
    /// Seconds of smoothing applied to the mouse before the camera reacts.
    static let mouseLag = 0.35
    /// Share of the visible half-width the cursor can roam without moving the camera.
    static let deadZone = 0.7
    /// Fastest pan, in screen widths per second.
    static let maxSpeed = 0.3
    /// The camera settles on a click before following again.
    static let holdAfterClick = 0.6
    /// In cropped vertical videos: how far the cursor can go sideways before the view follows.
    static let panDeadZone = 0.1
}

/// Damped spring that never overshoots its target ("clamp").
struct Spring {
    var value: Double
    var velocity = 0.0

    mutating func step(toward target: Double, stiffness: Double, dt: Double) {
        let damping = 12.0, mass = 1.5
        let before = target - value
        let force = stiffness * before - damping * velocity
        velocity += force / mass * dt
        value += velocity * dt
        if before * (target - value) < 0 {
            value = target
            velocity = 0
        }
    }
}

/// Spring for the virtual camera: eases in, eases out and never overshoots.
struct SmoothSpring {
    var value: Double
    private var velocity = 0.0
    private var goal: Double

    init(_ value: Double) {
        self.value = value
        self.goal = value
    }

    mutating func step(toward target: Double, stiffness: Double, dt: Double) {
        // The goal itself moves gradually, so the zoom does not start with a jolt.
        goal += (target - goal) * min(1, dt / 0.12)
        // Critically damped. At the default stiffness a zoom takes a bit over a second.
        let omega = (stiffness / 1.5).squareRoot() * 0.6
        velocity += (omega * omega * (goal - value) - 2 * omega * velocity) * dt
        value += velocity * dt
    }
}

struct FrameState {
    var zoom: Double
    var centerX: Double
    var centerY: Double
    var cursorX: Double
    var cursorY: Double
    /// Horizontal point to keep in view when the recording is cropped (vertical videos).
    var panX: Double
}

/// Precomputes the virtual camera and the smoothed cursor for the whole recording,
/// so that any frame can be rendered in any order.
struct MotionTrack {
    static let rate = 120.0
    private var states: [FrameState] = []

    init(project: Project) {
        let dt = 1.0 / MotionTrack.rate
        let count = max(1, Int(project.duration * MotionTrack.rate) + 1)
        let stiffness = project.style.springStiffness
        let samples = project.mouse
        let clicks = project.clicks.sorted { $0.down < $1.down }
        let zooms = project.zooms.sorted { $0.start < $1.start }

        var index = 0
        func rawMouse(at t: Double) -> (Double, Double) {
            guard !samples.isEmpty else { return (0.5, 0.5) }
            while index + 1 < samples.count && samples[index + 1].t <= t { index += 1 }
            return (samples[index].x, samples[index].y)
        }

        let first = samples.first.map { ($0.x, $0.y) } ?? (0.5, 0.5)
        var cursorX = Spring(value: first.0), cursorY = Spring(value: first.1)
        var zoom = SmoothSpring(1), centerX = SmoothSpring(0.5), centerY = SmoothSpring(0.5)
        var activeID: UUID?
        var focus = (x: 0.5, y: 0.5)
        var clickIndex = 0
        // A lagging copy of the mouse, so quick flicks do not drag the camera around.
        var calm = (x: first.0, y: first.1)
        var holdUntil = 0.0
        var panFocus = first.0
        var pan = SmoothSpring(first.0)
        var panClick = 0
        var panHoldUntil = 0.0

        states.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) * dt
            // Look slightly ahead so the smoothed cursor does not lag behind clicks.
            let mouse = rawMouse(at: t + 0.1)
            cursorX.step(toward: mouse.0, stiffness: stiffness * 2, dt: dt)
            cursorY.step(toward: mouse.1, stiffness: stiffness * 2, dt: dt)

            let ease = min(1, dt / CameraFollow.mouseLag)
            calm.x += (mouse.0 - calm.x) * ease
            calm.y += (mouse.1 - calm.y) * ease

            var targetZoom = 1.0
            var target = (x: 0.5, y: 0.5)
            var instant = false
            if let active = zooms.first(where: { t >= $0.start && t < $0.end }) {
                targetZoom = active.level
                instant = active.instant
                if active.mode == .manual {
                    focus = (active.targetX, active.targetY)
                } else {
                    if activeID != active.id { focus = (active.targetX, active.targetY) }
                    while clickIndex < clicks.count && clicks[clickIndex].down <= t + AutoZoom.leadIn {
                        let c = clicks[clickIndex]
                        if c.down >= active.start {
                            focus = (c.x, c.y)
                            holdUntil = c.down + CameraFollow.holdAfterClick
                        }
                        clickIndex += 1
                    }
                    // The camera stays still while the cursor is well inside the view. When it
                    // leaves, the camera pans after it at a limited speed.
                    if t >= holdUntil {
                        let reach = CameraFollow.deadZone * 0.5 / active.level
                        let step = CameraFollow.maxSpeed * dt
                        let wantedX = min(max(focus.x, calm.x - reach), calm.x + reach)
                        let wantedY = min(max(focus.y, calm.y - reach), calm.y + reach)
                        focus.x += min(max(wantedX - focus.x, -step), step)
                        focus.y += min(max(wantedY - focus.y, -step), step)
                    }
                    // Keep the focus where the view can actually go, so it never has to "walk back".
                    let limit = 0.5 / active.level
                    focus.x = min(max(focus.x, limit), 1 - limit)
                    focus.y = min(max(focus.y, limit), 1 - limit)
                }
                activeID = active.id
                target = focus
            } else {
                activeID = nil
            }
            // The view never leaves the canvas.
            let half = 0.5 / targetZoom
            target.x = min(max(target.x, half), 1 - half)
            target.y = min(max(target.y, half), 1 - half)

            if instant {
                zoom = SmoothSpring(targetZoom)
                centerX = SmoothSpring(target.x)
                centerY = SmoothSpring(target.y)
            } else {
                zoom.step(toward: targetZoom, stiffness: stiffness, dt: dt)
                centerX.step(toward: target.x, stiffness: stiffness, dt: dt)
                centerY.step(toward: target.y, stiffness: stiffness, dt: dt)
            }
            // The sideways view of cropped videos: same calm following, with or without zoom.
            let manual = zooms.first(where: { t >= $0.start && t < $0.end && $0.mode == .manual })
            let reach = CameraFollow.panDeadZone / targetZoom
            while panClick < clicks.count && clicks[panClick].down <= t + AutoZoom.leadIn {
                let c = clicks[panClick]
                if abs(c.x - panFocus) > reach { panFocus = c.x }
                panHoldUntil = c.down + CameraFollow.holdAfterClick
                panClick += 1
            }
            if let manual = manual {
                panFocus = manual.targetX
            } else if t >= panHoldUntil {
                let step = CameraFollow.maxSpeed * dt
                let wanted = min(max(panFocus, calm.x - reach), calm.x + reach)
                panFocus += min(max(wanted - panFocus, -step), step)
            }
            pan.step(toward: panFocus, stiffness: stiffness, dt: dt)

            // Zoom and position move at their own pace; keep the view inside the canvas meanwhile.
            let edge = 0.5 / max(zoom.value, 1)
            states.append(FrameState(zoom: zoom.value,
                                     centerX: min(max(centerX.value, edge), 1 - edge),
                                     centerY: min(max(centerY.value, edge), 1 - edge),
                                     cursorX: cursorX.value, cursorY: cursorY.value, panX: pan.value))
        }
    }

    func state(at t: Double) -> FrameState {
        let i = min(max(Int(t * MotionTrack.rate), 0), states.count - 1)
        return states[i]
    }
}
