///|
pub enum AnimationClock {
  Pending(current_time_ms~ : Double?)
  Running(start_time_ms~ : Double, current_time_ms~ : Double)
  Settled
}

///|
pub suberror InvalidAnimationClock {
  UnresolvedRunningTime
  UnknownPlayState(String)
}

///|
pub(all) struct OpacityKeyframe {
  offset : Double
  opacity : Double
  easing : String
}

///|
pub extern "js" fn animate_opacity(
  element : @dom.HTMLElement,
  from : Double,
  to : Double,
  duration_ms : Double,
  easing : String,
) -> @dom.Animation = "(el, f, t, duration, easing) => el.animate([{ opacity: f }, { opacity: t }], { duration, easing })"

///|
pub extern "js" fn cancel_animation(animation : @dom.Animation) -> Unit = "a => a.cancel()"

///|
pub extern "js" fn play_animation(animation : @dom.Animation) -> Unit = "a => a.play()"

///|
pub extern "js" fn animation_playback_rate(
  animation : @dom.Animation,
) -> Double = "a => a.playbackRate"

///|
pub extern "js" fn set_animation_start_time(
  animation : @dom.Animation,
  time : Double,
) -> Unit = "(a, t) => { a.startTime = t; }"

///|
pub extern "js" fn set_animation_current_time(
  animation : @dom.Animation,
  time : Double,
) -> Unit = "(a, t) => { a.currentTime = t; }"

///|
pub extern "js" fn set_animation_playback_rate(
  animation : @dom.Animation,
  rate : Double,
) -> Unit = "(a, r) => { a.playbackRate = r; }"

///|
extern "js" fn animation_pending(a : @dom.Animation) -> Bool = "a => a.pending"

///|
extern "js" fn animation_play_state(a : @dom.Animation) -> String = "a => a.playState"

///|
extern "js" fn animation_start_time(
  a : @dom.Animation,
) -> @dom_js.Nullable[Double] = "a => a.startTime"

///|
extern "js" fn animation_current_time(
  a : @dom.Animation,
) -> @dom_js.Nullable[Double] = "a => a.currentTime"

///|
pub fn animation_clock(
  animation : @dom.Animation,
) -> AnimationClock raise InvalidAnimationClock {
  let current_time_ms = animation_current_time(animation).to_option()
  if animation_pending(animation) {
    return Pending(current_time_ms~)
  }
  match animation_play_state(animation) {
    "running" =>
      match (animation_start_time(animation).to_option(), current_time_ms) {
        (Some(start_time_ms), Some(current_time_ms)) =>
          Running(start_time_ms~, current_time_ms~)
        _ => raise UnresolvedRunningTime
      }
    "idle" | "paused" | "finished" => Settled
    state => raise UnknownPlayState(state)
  }
}

///|
extern "js" fn idle_animation(
  el : @dom.HTMLElement,
  keyframes : @js.Any,
  duration : Double,
  iterations : Double,
) -> @dom.Animation = "(el, kf, duration, iterations) => new Animation(new KeyframeEffect(el, kf, { duration, iterations }), el.ownerDocument.timeline)"

///|
pub fn idle_opacity_animation(
  element : @dom.HTMLElement,
  keyframes : ArrayView[OpacityKeyframe],
  duration_ms~ : Double,
  iterations~ : Double,
) -> @dom.Animation {
  let frames = @js.array()
  for k in keyframes {
    let f = @js.object()
    f.set("offset", @js.any(k.offset))
    f.set("opacity", @js.any(k.opacity))
    f.set("easing", @js.any(k.easing))
    frames.call("push", [f]) |> ignore
  }
  idle_animation(element, frames, duration_ms, iterations)
}
