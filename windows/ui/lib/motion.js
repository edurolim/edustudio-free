// Virtual camera and smoothed cursor. Line by line port of mac/Sources/Motion.swift:
// keep the numbers in sync so both versions move the same way.

import { AutoZoom } from './model.js';

export const CameraFollow = {
  // Seconds of smoothing applied to the mouse before the camera reacts.
  mouseLag: 0.35,
  // Share of the visible half-width the cursor can roam without moving the camera.
  deadZone: 0.7,
  // Fastest pan, in screen widths per second.
  maxSpeed: 0.3,
  // The camera settles on a click before following again.
  holdAfterClick: 0.6,
  // In cropped vertical videos: how far the cursor can go sideways before the view follows.
  panDeadZone: 0.1,
};

export const RATE = 120;

const clamp = (v, low, high) => Math.min(Math.max(v, low), high);

/** Damped spring that never overshoots its target. */
class Spring {
  constructor(value) {
    this.value = value;
    this.velocity = 0;
  }
  step(target, stiffness, dt) {
    const damping = 12;
    const mass = 1.5;
    const before = target - this.value;
    const force = stiffness * before - damping * this.velocity;
    this.velocity += (force / mass) * dt;
    this.value += this.velocity * dt;
    if (before * (target - this.value) < 0) {
      this.value = target;
      this.velocity = 0;
    }
  }
}

/** Spring for the virtual camera: eases in, eases out and never overshoots. */
class SmoothSpring {
  constructor(value) {
    this.value = value;
    this.velocity = 0;
    this.goal = value;
  }
  step(target, stiffness, dt) {
    // The goal itself moves gradually, so the zoom does not start with a jolt.
    this.goal += (target - this.goal) * Math.min(1, dt / 0.12);
    // Critically damped. At the default stiffness a zoom takes a bit over a second.
    const omega = Math.sqrt(stiffness / 1.5) * 0.6;
    this.velocity += (omega * omega * (this.goal - this.value) - 2 * omega * this.velocity) * dt;
    this.value += this.velocity * dt;
  }
}

/** Precomputes the whole recording, so any frame can be drawn in any order. */
export class MotionTrack {
  constructor(project) {
    const dt = 1 / RATE;
    const count = Math.max(1, Math.floor(project.duration * RATE) + 1);
    const stiffness = project.style.springStiffness;
    const samples = project.mouse;
    const clicks = [...project.clicks].sort((a, b) => a.down - b.down);
    const zooms = [...project.zooms].sort((a, b) => a.start - b.start);

    let index = 0;
    const rawMouse = (t) => {
      if (!samples.length) return [0.5, 0.5];
      while (index + 1 < samples.length && samples[index + 1].t <= t) index += 1;
      return [samples[index].x, samples[index].y];
    };

    const first = samples.length ? [samples[0].x, samples[0].y] : [0.5, 0.5];
    const cursorX = new Spring(first[0]);
    const cursorY = new Spring(first[1]);
    let zoom = new SmoothSpring(1);
    let centerX = new SmoothSpring(0.5);
    let centerY = new SmoothSpring(0.5);
    let activeID = null;
    let focus = { x: 0.5, y: 0.5 };
    let clickIndex = 0;
    // A lagging copy of the mouse, so quick flicks do not drag the camera around.
    const calm = { x: first[0], y: first[1] };
    let holdUntil = 0;
    let panFocus = first[0];
    const pan = new SmoothSpring(first[0]);
    let panClick = 0;
    let panHoldUntil = 0;

    this.states = new Array(count);
    for (let i = 0; i < count; i++) {
      const t = i * dt;
      // Look slightly ahead so the smoothed cursor does not lag behind clicks.
      const mouse = rawMouse(t + 0.1);
      cursorX.step(mouse[0], stiffness * 2, dt);
      cursorY.step(mouse[1], stiffness * 2, dt);

      const ease = Math.min(1, dt / CameraFollow.mouseLag);
      calm.x += (mouse[0] - calm.x) * ease;
      calm.y += (mouse[1] - calm.y) * ease;

      let targetZoom = 1;
      let target = { x: 0.5, y: 0.5 };
      let instant = false;
      const active = zooms.find((z) => t >= z.start && t < z.end);
      if (active) {
        targetZoom = active.level;
        instant = active.instant;
        if (active.mode === 'manual') {
          focus = { x: active.targetX, y: active.targetY };
        } else {
          if (activeID !== active.id) focus = { x: active.targetX, y: active.targetY };
          while (clickIndex < clicks.length && clicks[clickIndex].down <= t + AutoZoom.leadIn) {
            const c = clicks[clickIndex];
            if (c.down >= active.start) {
              focus = { x: c.x, y: c.y };
              holdUntil = c.down + CameraFollow.holdAfterClick;
            }
            clickIndex += 1;
          }
          // The camera stays still while the cursor is well inside the view. When it
          // leaves, the camera pans after it at a limited speed.
          if (t >= holdUntil) {
            const reach = (CameraFollow.deadZone * 0.5) / active.level;
            const step = CameraFollow.maxSpeed * dt;
            const wantedX = clamp(focus.x, calm.x - reach, calm.x + reach);
            const wantedY = clamp(focus.y, calm.y - reach, calm.y + reach);
            focus.x += clamp(wantedX - focus.x, -step, step);
            focus.y += clamp(wantedY - focus.y, -step, step);
          }
          // Keep the focus where the view can actually go, so it never has to "walk back".
          const limit = 0.5 / active.level;
          focus.x = clamp(focus.x, limit, 1 - limit);
          focus.y = clamp(focus.y, limit, 1 - limit);
        }
        activeID = active.id;
        target = { x: focus.x, y: focus.y };
      } else {
        activeID = null;
      }
      // The view never leaves the canvas.
      const half = 0.5 / targetZoom;
      target.x = clamp(target.x, half, 1 - half);
      target.y = clamp(target.y, half, 1 - half);

      if (instant) {
        zoom = new SmoothSpring(targetZoom);
        centerX = new SmoothSpring(target.x);
        centerY = new SmoothSpring(target.y);
      } else {
        zoom.step(targetZoom, stiffness, dt);
        centerX.step(target.x, stiffness, dt);
        centerY.step(target.y, stiffness, dt);
      }
      // The sideways view of cropped videos: same calm following, with or without zoom.
      const manual = zooms.find((z) => t >= z.start && t < z.end && z.mode === 'manual');
      const reach = CameraFollow.panDeadZone / targetZoom;
      while (panClick < clicks.length && clicks[panClick].down <= t + AutoZoom.leadIn) {
        const c = clicks[panClick];
        if (Math.abs(c.x - panFocus) > reach) panFocus = c.x;
        panHoldUntil = c.down + CameraFollow.holdAfterClick;
        panClick += 1;
      }
      if (manual) {
        panFocus = manual.targetX;
      } else if (t >= panHoldUntil) {
        const step = CameraFollow.maxSpeed * dt;
        const wanted = clamp(panFocus, calm.x - reach, calm.x + reach);
        panFocus += clamp(wanted - panFocus, -step, step);
      }
      pan.step(panFocus, stiffness, dt);

      // Zoom and position move at their own pace; keep the view inside the canvas meanwhile.
      const edge = 0.5 / Math.max(zoom.value, 1);
      this.states[i] = {
        zoom: zoom.value,
        centerX: clamp(centerX.value, edge, 1 - edge),
        centerY: clamp(centerY.value, edge, 1 - edge),
        cursorX: cursorX.value,
        cursorY: cursorY.value,
        panX: pan.value,
      };
    }
  }

  state(t) {
    const i = clamp(Math.floor(t * RATE), 0, this.states.length - 1);
    return this.states[i];
  }
}
