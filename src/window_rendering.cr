module Crysterm
  # Rendering and drawing optimization flags.
  #
  # Smart CSR: Perform CSR optimization on all elements, not just full-width
  # ones (uniform cells to their sides). Known to cause flickering with
  # non-full-width elements, but more optimal for terminal rendering.
  #
  # Fast CSR: Enable CSR on any element within `render.csr_threshold` columns
  # (see `Config`) of the window edges. Faster than smart_csr, but may flicker
  # depending on what's on each side.
  #
  # BCE: Perform back_color_erase optimizations for terminals that support it.
  # Also works on terminals that don't, but only on lines with the default
  # background color.
  #
  # DamageTracking: Per-widget damage tracking — **on by default**. Re-composites
  # only the changed subtrees (clearing their old footprint first) and keeps the
  # rest of the previous frame's buffer, making a 1-of-N update cost ~O(changed)
  # instead of O(N). Falls back to a full re-composite for cases it can't track
  # (multi-plane, nested layers, border docking, out-of-cell-model writes), so
  # it is always output-equivalent.
  #
  # NOTE: damage tracking observes mutations made through the tracked
  # setters (`content=`, geometry/size setters, `show`/`hide`, `scroll`, child
  # add/remove), `Widget#update`/`#update!`, and — via the
  # per-frame `Style#attr_revision` sweep — in-place mutation of a style's
  # attribute fields (`widget.style.bg = ...`: fg/bg/SGR flags/visible). An
  # in-place change to a *non*-attribute style field (border, padding, …) is
  # still not observed; call `widget.update` after one (or use `#restyle`,
  # which does). Note the sweep repaints on the next frame — something must
  # still schedule one (a timer/`every` animation does; a lone in-place write
  # from idle code should use `#restyle`/`update`, which also ring the
  # render doorbell).
  @[Flags]
  enum OptimizationFlag
    FastCSR
    SmartCSR
    BCE
    DamageTracking
  end

  # Overflow behavior when rendering and drawing elements.
  enum Overflow
    Ignore        # Render without changes (part goes out of window and is not visible)
    Hidden        # Clip children to this widget's rectangle (like CSS `overflow: hidden`), even when not scrollable
    ShrinkWidget  # Make the Widget smaller to fit
    SkipWidget    # Do not render that widget
    StopRendering # End rendering cycle (leave current and remaining widgets unrendered)
    MoveWidget    # Move widget so it doesn't overflow, if possible (e.g. auto-completion popups)
    # `SkipWidget` / `StopRendering` are focus-safe: the flow engine routes both
    # through `Layout#skip_subtree`, which nils the subtree's `lpos` AND sets
    # `layout_suppressed`, so the focus walk (`Window#focusable_here?`) and mouse
    # hit-testing (both of which need a live `lpos`) exclude the unrendered widgets.
  end

  class Window
    # Things related to rendering (setting up memory state for display)

    # No flags, default fg, default bg. An `Int64` (see `Crysterm::Attr`).
    DEFAULT_ATTR = Attr.pack(0, Attr::COLOR_DEFAULT, Attr::COLOR_DEFAULT)
    DEFAULT_CHAR = ' '

    # ---- Single-threaded rendering model -----------------------------------
    #
    # Crysterm renders on ONE fiber, Qt-style. The render fiber (`render_loop`)
    # is the sole owner of the cell buffer (`@lines`) and the only place widgets
    # are painted. Fibers being cooperative, it never runs in parallel with the
    # input/handler fibers, so no locks are needed on widget state.
    #
    # Coordination is a single capacity-1 channel used as a coalescing
    # "doorbell": `schedule_render` rings it (extra rings while one is pending
    # are dropped, batching bursts into one frame), and `render_loop` consumes
    # the ring *before* rendering, so a change made during a render re-rings the
    # doorbell and is picked up next frame (no lost updates). The channel is the
    # only cross-fiber primitive, so `schedule_render`/`post` may be called from
    # any fiber; offloaded work must mutate widgets via `post` to land on the
    # render fiber rather than concurrently.

    # Coalescing render doorbell (capacity 1: at most one render pending).
    @render_wakeup = Channel(Nil).new 1

    # Set by `#destroy` to make `render_loop` exit on its next wake-up.
    @render_stop = false

    # The fiber currently running `render_loop`, so `#revive` can wait for a
    # stopped loop to actually exit before respawning — a woken-but-not-yet-
    # exited old fiber would coalesce away the revival repaint's doorbell ring.
    @_render_loop_fiber : Fiber?

    # Generation of the current render/resize loop fibers. `#revive` bumps it
    # and spawns replacement loops capturing the new value; each loop exits once
    # its captured generation no longer matches, so an old fiber that hasn't yet
    # observed its stop flag terminates instead of racing its replacement for
    # the same doorbell (revival resets the stop flags, so they alone can't tell
    # old fibers from new).
    @loop_generation = 0

    # Closures queued by other fibers to run *on the render fiber*, applied
    # just before the next render. The marshaling boundary (Qt's queued
    # connection / `postEvent`).
    @ui_queue = Channel(Proc(Nil)).new UI_QUEUE_CAPACITY

    # The `done` callbacks of `#pump`s posted to `@ui_queue` and not yet run
    # there. `#destroy` runs what is left (`#run_pump_releases`): the queue's
    # other jobs are dropped with the window, but these release what their
    # reader held (a pipe, a child process).
    @pump_releases = [] of Proc(Nil)

    # How many `#post` jobs wait before a poster blocks (`Channel` capacity).
    UI_QUEUE_CAPACITY = 1024

    # Minimum delay between frames (also the FPS cap, ~60 fps).
    property frame_interval : Time::Span = Config.render_frame_interval.seconds

    # Monotonic time of the last completed render; nil until the first render
    # so the very first request paints immediately.
    @last_render_at : Time::Instant? = nil

    # Whether the window's animations pause while the terminal window is
    # unfocused (`#terminal_focused?` false, per DEC 1004 reports): the clocks
    # behind CSS animations and transitions, fades and pulses,
    # `Effect::Animated`, animated media and gradients hold
    # (`#animations_paused?`, `FrameClock#pause_while`), so a background
    # window's animations stop burning CPU on frames nobody sees. Everything
    # else goes on and paints as it does focused — timers, `#post` jobs, a
    # text another window edits — the way a browser throttles a hidden tab's
    # animation frames but not its content. The focus-in report repaints,
    # and the animations pick up where the time has brought them. Requires
    # focus reports to flow (`#send_focus?` plus enabled mouse reporting);
    # without them the window is assumed focused and this is inert. Defaults
    # to `Config.render_pause_when_unfocused`.
    property? pause_when_unfocused : Bool = Config.render_pause_when_unfocused

    # Whether the render loop collects garbage in the idle gap right after a
    # frame is flushed, when the heap is near the collector's natural trigger —
    # see `Config` `render.idle_gc`. Placement only: total GC work is unchanged,
    # but the pause lands between frames instead of inside a later frame's
    # render/draw phase (where it reads as a multi-FPS loss on an animation).
    property? idle_gc : Bool = Config.render_idle_gc

    # Whether the window's animations hold right now: the unfocused-pause is
    # on (`#pause_when_unfocused?`) and the terminal window is unfocused. The
    # gate a widget's animation clocks read (`Widget#animations_paused?`,
    # `FrameClock#pause_while`); the render loop itself paints on.
    def animations_paused? : Bool
      pause_when_unfocused? && !terminal_focused?
    end

    # Rings a coalescing doorbell: a non-blocking send on a capacity-1 channel.
    # If a notification is already pending the send is dropped, so a burst of
    # calls collapses into the single wake-up the loop eventually observes.
    private def ring(ch : Channel(Nil)) : Nil
      select
      when ch.send nil
      else
      end
    end

    # Requests a render ↔ `QWidget::update()`. Non-blocking and coalescing;
    # safe to call from any fiber. Multiple calls before the frame is produced
    # collapse into one. For a synchronous frame built on the calling fiber see
    # `#repaint`.
    def update : Nil
      schedule_render
    end

    # Internal primitive behind `#update`: rings the render fiber's coalescing
    # doorbell. Public API is `#update`.
    protected def schedule_render : Nil
      ring @render_wakeup
    end

    # True only while `#repaint` is building a frame on the render fiber.
    getter? in_render : Bool = false

    # The fiber currently inside `#_render`, captured while `@in_render` is set.
    # `#request_frame` suppresses only same-fiber calls (a layout setter writing
    # geometry mid-frame): a cross-fiber mutation can land only at one of
    # `_render`'s yield points (`flush_frame`'s tty write, a `PreRender`/
    # `Rendered` handler that does IO), describes state absent from the frame
    # being built, and must still ring the doorbell for a follow-up frame.
    @in_render_fiber : Fiber? = nil

    # Requests a frame on behalf of a *state-changing setter* (geometry,
    # content, visibility, widget state). Identical to `#schedule_render`,
    # except it is a no-op while a frame is already being built.
    #
    # That exception is the whole point: layout engines assign child geometry
    # *during* the frame, through these very setters, so ringing the doorbell
    # would mark the frame dirty from inside itself and spin the render loop at
    # the FPS cap forever on an idle UI. Anything a layout writes is painted by
    # the frame that wrote it, so there is nothing to schedule.
    #
    # `#update` / `Widget#update!` stay unconditional: an
    # explicit request from a `PreRender`/`Rendered` handler is a deliberate
    # ask for another frame, and must still be honored.
    #
    # The suppression is scoped to the render fiber itself: only a setter run
    # *by* `repaint` (a layout assigning geometry mid-frame) is part of the
    # frame being built and must not re-arm the doorbell. A call from any other
    # fiber can only reach here at one of `repaint`'s yield points — so it
    # describes a mutation the in-flight frame predates — and must ring the
    # doorbell so `render_loop` produces a follow-up frame (no lost updates).
    protected def request_frame : Nil
      schedule_render unless @in_render && Fiber.current.same?(@in_render_fiber)
    end

    # Queues `block` to run on the render fiber just before the next render,
    # then schedules that render. Use to apply results computed off the render
    # fiber (a background fiber, or a thread) to widgets,
    # keeping all widget mutation on the single render fiber — no locks needed.
    # A job posted to a destroyed window is dropped: nothing would run it.
    def post(&block : Proc(Nil)) : Nil
      post?(&block)
    end

    # `#post`, telling whether *block* was queued: `false` once the window is
    # destroyed, when the queue is closed and nothing would ever run the job
    # (`Window#destroy` closes it, which also wakes a poster parked on a full
    # queue — `#pump`'s reader with no render fiber left to drain it). A
    # caller serving several windows learns from it that this one is gone
    # and can hand the job to another, as a reader feeding a document shown
    # in more than one window does. `true` does not promise the job runs:
    # one still queued when the window is destroyed is dropped with it (as
    # Qt drops the events posted to a deleted object), so a job that must
    # not be lost keeps its data where another window's job can find it.
    #
    # ```
    # windows.select! { |w| w.post? { show line, in_window: w } } # drops the destroyed ones
    # ```
    def post?(&block : Proc(Nil)) : Bool
      @ui_queue.send block
      schedule_render
      true
    rescue Channel::ClosedError
      false
    end

    # Reads *io* line by line on a fiber of its own and hands each line to
    # *block* on the render fiber (`#post`) as it arrives — a document
    # streaming in on standard input, a command's output into a log. Lines
    # keep their terminator, so they concatenate back to the input (the
    # last may lack one). When the read ends, *done* runs on the render
    # fiber after the last line, with the `IO::Error` that cut the stream
    # short or `nil` at a clean end (without *done*, such an error is
    # logged). *name* names the reader fiber.
    #
    # The window's end is the stream's: once the window is destroyed the
    # reader stops at the next line (what it has read is dropped, as the
    # render fiber that would have shown it is gone) and *done* runs at once,
    # on the reader fiber — the only one left, and nothing else touches the
    # widgets by then — so what it releases (a pipe, a child process) is
    # released. The same goes for a *done* posted but not yet run when the
    # window is destroyed: `#destroy` runs it. *io* itself is the caller's to
    # close.
    #
    # ```
    # window.pump(STDIN, done: ->(e : IO::Error?) { viewer.flush_markdown }) do |line|
    #   viewer.append_markdown line
    # end
    # ```
    def pump(io : IO, *, name : String? = nil, done : Proc(IO::Error?, Nil)? = nil, &block : String ->) : Nil
      spawn name: name do
        error = nil
        begin
          # A block parameter, not a `while line = io.gets` loop variable:
          # the posted closure must capture this line, and a loop variable
          # would have moved on (to `nil` at the end) by the time the render
          # fiber runs it. A post refused (the window destroyed, under a full
          # queue or not) ends the read.
          io.each_line(chomp: false) do |line|
            break unless post? { block.call line }
          end
        rescue ex : IO::Error
          error = ex
        end
        if finish = done
          # Runs *done* once, whichever of the render fiber (the posted job)
          # and `#destroy` (the job dropped with the window) gets to it first.
          # The explicit `nil` breaks the inference cycle when *done* itself
          # ends up posting (a refresh in the callback).
          released = false
          release = -> do
            unless released
              released = true
              finish.call(error)
            end
            nil
          end
          # Listed before the post: a full queue parks this fiber in `send`,
          # and the render fiber may run the job before the post returns.
          @pump_releases << release
          unless post? { @pump_releases.delete release; release.call }
            # With the window gone the callback runs here, as the doc above
            # says.
            @pump_releases.delete release
            release.call
          end
        elsif error
          # With no one to tell, an error that cut the stream short is at
          # least on record.
          ::Log.warn(exception: error) { "Crysterm: Window#pump stream ended with an error" }
        end
      end
    end

    # Runs the `#pump` `done` callbacks still queued when the window is
    # destroyed (see `@pump_releases`), returning the first error one raised
    # (later ones are logged) for `#destroy` to re-raise once it is through.
    private def run_pump_releases : Exception?
      error = nil
      while release = @pump_releases.shift?
        begin
          release.call
        rescue ex
          if error
            ::Log.error(exception: ex) { "Crysterm: another Window#pump done callback raised during Window#destroy" }
          else
            error = ex
          end
        end
      end
      error
    end

    # Runs every currently-queued `post` closure on the render fiber. Drains
    # without blocking (stops as soon as the queue is empty).
    private def drain_ui_queue
      loop do
        # A job that destroyed the window (or one `#destroy` ran under, while
        # it waited) ends the drain: a closed channel still hands out what it
        # buffered, and the jobs left are dropped with the window.
        break if @render_stop
        select
        when job = @ui_queue.receive?
          # `nil` once the queue is closed and empty.
          break unless job
          begin
            job.call
          rescue ex
            # A posted job must never kill the render fiber: that would freeze
            # the whole UI and drain no further jobs. A cross-fiber caller
            # needing the failure captures it inside its own job and re-raises
            # on the requesting fiber; anything else is an escaped error the
            # application's policy handles (`Application#handler_raised`).
            (application || Application.global).handler_raised ex
          end
        else
          break
        end
      end
    end

    # Fixed-size ring buffer yielding the running average of the last
    # `capacity` values pushed into it. The generic implementation lives in
    # the crystallabs-helpers shard.
    alias Average = Crystallabs::Helpers::RunningAverage

    # ---- Per-frame performance measurements --------------------------------
    #
    # Updated at the end of every `repaint`; read by an optional `Widget::FPS`
    # overlay (or any other observer). Describe the frame just produced. A
    # `Widget::FPS` renders as a child — before these are refreshed — so it
    # always shows the previous frame's numbers, as a frame-rate counter wants.

    # Whether anything has read a per-frame metric. Reading any metric getter
    # below arms this the first time (e.g. a `Widget::FPS` overlay compositing
    # for the first time). While it stays `false`, `_render_frame` takes a single
    # `t1`/`t3` frame-clock pair and skips the intermediate split reads and the
    # rate/throughput divisions; once armed, every frame is fully instrumented.
    @metrics_observed = false

    # Defines a per-frame metric getter that arms `@metrics_observed` on first
    # read, so the render loop begins computing the fine-grained figures as soon
    # as an observer appears (and not before).
    private macro observed_getter(decl)
      @{{ decl.var }} : {{ decl.type }} = {{ decl.value }}

      def {{ decl.var }} : {{ decl.type }}
        @metrics_observed = true
        @{{ decl.var }}
      end
    end

    # Frames/sec the render (compositing widgets into the cell buffer) phase
    # could sustain: `1 / render_time`. The "R" in the classic `R/D/FPS`.
    # ameba:disable Lint/UselessAssign
    observed_getter render_rate : Int32 = 0

    # Frames/sec the draw (diffing the buffer and encoding escapes into the
    # frame buffer) phase could sustain: `1 / draw_time`. The "D". Measures only
    # the CPU-bound diff/encode, never a terminal-backpressure stall.
    # ameba:disable Lint/UselessAssign
    observed_getter draw_rate : Int32 = 0

    # Frames/sec the flush (writing the built frame to the terminal) phase could
    # sustain: `1 / flush_time`. On an unbuffered tty this is a blocking
    # `write()`, so it — not `draw_rate` — is where terminal backpressure lands
    # (the write stalls at the terminal's refresh cadence once the per-frame
    # payload exceeds the pty buffer).
    # ameba:disable Lint/UselessAssign
    observed_getter flush_rate : Int32 = 0

    # Frames/sec the whole frame could sustain: `1 / (render_time + draw_time)`.
    # The "FPS".
    # ameba:disable Lint/UselessAssign
    observed_getter frame_rate : Int32 = 0

    # Bytes/sec the draw phase wrote to the terminal this frame:
    # `last_draw_bytes / frame_time`. An instantaneous, per-frame figure (what
    # continuous rendering would sustain), not a wall-clock average;
    # `Widget::FPS` smooths it via its rolling average.
    # ameba:disable Lint/UselessAssign
    observed_getter throughput : Int32 = 0

    # Bytes/sec actually sent to the terminal, measured over wall-clock time:
    # `last_draw_bytes / (this_frame_start - previous_frame_start)`. Unlike
    # `throughput`, divides by the real interval *between* frames (including
    # the idle gap while the render loop parks), so it reflects sustained
    # traffic and integrates over time to `bytes_written`. Zero on the first
    # frame (no previous frame to measure against).
    # ameba:disable Lint/UselessAssign
    observed_getter throughput_actual : Int32 = 0

    # Start instant (`t1`) of the previous `repaint`, used to compute the
    # wall-clock interval for `throughput_actual`. Nil before the first frame.
    @last_frame_start : Time::Instant? = nil

    # Raw per-frame durations (nanoseconds) of the most recent `repaint`,
    # exposed for benchmarking harnesses wanting the precise split without the
    # lossy `Int32` frames/sec rounding of `render_rate`/`draw_rate`.
    # ameba:disable Lint/UselessAssign
    observed_getter render_ns_last : Int64 = 0
    # ameba:disable Lint/UselessAssign
    observed_getter draw_ns_last : Int64 = 0
    # ameba:disable Lint/UselessAssign
    observed_getter flush_ns_last : Int64 = 0

    # `numerator / seconds` as an `Int32`, guarding the sub-microsecond case
    # where `seconds` rounds to zero (avoiding a `1 // 0.0`-style overflow) and
    # clamping large results to `Int32::MAX`.
    private def per_second(numerator, seconds : Float64) : Int32
      return 0 if seconds <= 0
      rate = numerator / seconds
      rate >= Int32::MAX ? Int32::MAX : rate.to_i
    end

    protected def render_loop(generation : Int32 = 0)
      loop do
        # Park until a render is requested. Consuming the doorbell *here*,
        # before rendering, closes the lost-update window: a `schedule_render`
        # that fires while `repaint` runs re-rings it and triggers another frame.
        @render_wakeup.receive
        # Exit when woken by `#destroy`, or when superseded by a newer loop
        # fiber (`#revive` bumped the generation after this fiber spawned).
        break if @render_stop || generation != @loop_generation

        # Apply any posted UI jobs first, on this (the render) fiber.
        drain_ui_queue

        # While disconnected (between a window closing and a reattach), keep
        # the fiber alive but don't paint — `repaint` would write to a
        # closed/absent output. `#connect` renders explicitly once bound again.
        # Nor while hidden (`#hide`): the terminal is handed back, and a frame
        # would land on the shell's screen. `#show` repaints everything.
        next unless @connected && @visible

        # On a device shared by several windows, only the device-active window
        # may paint the shared terminal: a background sibling still gets rung by
        # its own timers/transitions/`post` jobs, and its frame diff (against its
        # private `@flushed_lines`) would splice its changed cells — and re-move
        # the shared hardware cursor — over the active window's display. Deferred
        # changes are not lost: `Application#activate` reallocs, poisons
        # `@flushed_lines`, and fully repaints when this window is raised. True
        # for unmanaged/solo windows, so single-window programs are unaffected.
        next unless device_active_window?

        # Trailing throttle: the first request after an idle period renders
        # immediately; back-to-back requests are spaced out to honor
        # `frame_interval` (the FPS cap) without adding latency to an isolated
        # update.
        @last_render_at.try do |last|
          elapsed = Time.instant - last
          frame = frame_interval
          sleep(frame - elapsed) if elapsed < frame
        end

        # Re-check liveness after the throttle sleep. In an animating UI the
        # render fiber spends most of each frame period parked in that `sleep`,
        # so a `#destroy`/`#disconnect` on another fiber very often lands inside
        # it — teardown restores the terminal (or hands a shared device back to
        # a sibling) while we sleep. Rendering now would diff and write a full
        # frame to a terminal this window no longer owns, dumping the dead UI
        # into the user's shell scrollback (detach) or over the surviving
        # sibling (shared device). The `rescue IO::Error` below only covers the
        # closed-fd case, not those still-open outputs.
        break if @render_stop || generation != @loop_generation
        next unless @connected && @visible
        # Re-check device ownership after the throttle sleep too: an
        # `activate` on another fiber can hand the display to a sibling while
        # we sleep, and painting now would write over it (mirrors the
        # `@connected` recheck above).
        next unless device_active_window?

        begin
          repaint
          @last_render_at = Time.instant
          # The frame is flushed and the loop is about to park: if the heap is
          # close to the collector's natural trigger, collect NOW — the pause
          # overlaps the terminal digesting the frame just written, instead of
          # firing mid-allocation inside a later frame's render/draw phase.
          idle_gc_collect if @idle_gc
        rescue ex : IO::Error
          # Output vanished mid-paint — almost always because the window was
          # closed (or `#disconnect` ran) in the gap after the `@connected`
          # check above. If no longer connected, expected: swallow it and keep
          # the loop alive for a later `#connect`/reattach. If still connected,
          # it's a genuine output failure. Raising here would only end this
          # fiber, never reaching the code driving the window, so hand it to
          # `Event::OutputFailed` handlers (an `exec` loop tears down and
          # re-raises it). Raise only when nobody handles it.
          next unless @connected
          raise ex unless has_handlers? ::Crysterm::Event::OutputFailed
          emit ::Crysterm::Event::OutputFailed, ex
        rescue ex
          # Any other error while painting (a widget's paint raising) used to
          # end this fiber alone: a frozen screen with live input, no message.
          # Hand it to the application, which quits and raises it from `exec`.
          next unless @connected
          (application || Application.global).render_raised ex
        end
      end
    end

    # The idle-gap collection behind `#idle_gc?`: run a full collection when
    # allocation since the last one has consumed most of the heap's free space
    # (3/4 — early enough that the natural trigger, which fires around the
    # free-space mark, is never reached mid-frame; late enough that light
    # allocation never collects here at all). Runs on the render fiber right
    # after a flush, so the pause coincides with the terminal processing the
    # written frame.
    private def idle_gc_collect : Nil
      stats = GC.stats
      free = stats.free_bytes
      return if free == 0
      GC.collect if stats.bytes_since_gc > free // 4 * 3
    end

    # Rows where line-drawing characters were emitted this frame and need
    # re-evaluation by the docking pass.
    #
    # :nodoc: per-frame render bookkeeping.
    property junction_stops = {} of Int32 => Bool

    # Like `#junction_stops`, but for line-drawing rows emitted by widgets
    # rendering into a *compositing plane* (an overlay, e.g. a `Menu` chain).
    # Docking on the plane's own buffer — not the composited base — joins
    # overlapping overlay borders to each other without joining them to the
    # content the overlay floats over.
    #
    # :nodoc: per-frame render bookkeeping.
    property plane_junction_stops = {} of Int32 => Bool

    # Rendering optimizations.
    property optimization : OptimizationFlag = OptimizationFlag::None

    # Default cell attribute — the blank-cell fill the buffer/diff use. Lives on
    # the `Window` because it owns the cell buffer and rendering; the global
    # fallbacks are the `DEFAULT_ATTR`/`DEFAULT_CHAR` constants, and a per-window
    # property lets one surface override them.
    property default_attr : Int64 = DEFAULT_ATTR

    # Default cell character (see `#default_attr`).
    property default_char : Char = DEFAULT_CHAR

    # Automatically "dock" borders with other elements instead of overlapping,
    # depending on position.
    #     These border-overlapped elements:
    #     ┌─────────┌─────────┐
    #     │ box1    │ box2    │
    #     └─────────└─────────┘
    #     Become:
    #     ┌─────────┬─────────┐
    #     │ box1    │ box2    │
    #     └─────────┴─────────┘
    property? border_junctions : Bool = Config.window_border_junctions

    # The scene's light source — the default every widget's relief shading,
    # weight bevel and auto-placed shadow follow unless the widget overrides
    # it (`Style#light`). A scene-coherence property like `border_junctions`:
    # mixed light directions on one screen read as broken, so the direction
    # lives here and widgets opt out individually. The default (NW
    # directional) reproduces the classic hardcoded top-left lighting
    # bit for bit. Accepts a `Light`, or a bare direction
    # (`Light::Direction` / `:se`) for a directional light from there.
    getter light : Light = Light::DEFAULT

    def light=(value : Light | Light::Direction | Symbol) : Light
      value = Light.from value
      return value if @light == value
      @light = value
      update if @renders > 0
      value
    end

    # Dockable borders won't dock if colors/attributes differ. This allows
    # docking regardless, which may produce odd multi-colored borders. Exposed
    # so a widget docking its own line art honors the same contrast policy.
    getter junction_contrast : JunctionContrast = Config.render_junction_contrast

    # Runtime-settable: the docking pass re-evaluates every stop row each
    # frame, so a mode change takes effect on the next render. The repaint is
    # requested here — junction cells whose mode-dependent char/blend changed
    # sit on rows no widget marked dirty this frame.
    def junction_contrast=(value : JunctionContrast) : JunctionContrast
      return value if @junction_contrast == value
      @junction_contrast = value
      update if @renders > 0
      value
    end

    # Grid of desired cell contents (the "framebuffer") — one `Row` of `Cell`s
    # per screen row. Written only through the ivar by the render/alloc path,
    # so the accessor is getter-only. Named for what it holds: `cell_rows` is
    # the window's *cell* grid, unrelated to the text-content `Widget#lines`
    # (the ivar stays `@lines`).
    @lines = Array(Row).new

    # :ditto:
    def cell_rows : Array(Row)
      @lines
    end

    # Cells as last flushed to the terminal, diffed against `#cell_rows` each
    # draw. Getter-only for the same reason as `#cell_rows`; no Widget-side
    # name collides with it, so it keeps the historical `lines` suffix.
    getter flushed_lines = Array(Row).new

    # Compositing planes, keyed by z-index — one per distinct `z_index` among
    # the layered widgets (see `Plane`). Empty unless something declares a
    # layer, so a plain UI allocates none and the render path is unchanged.
    @planes = {} of Int32 => Plane

    # Widgets deferred to a plane this frame (those with a `style.z_index`, at
    # any nesting depth). Collected during the base render, drained and cleared
    # each frame by `#composite_planes`.
    @layer_widgets = [] of Widget

    # True only while `#composite_planes` is rendering a layer into its plane,
    # so a z-indexed widget *inside* a layer renders inline there instead of
    # being deferred again (nested layers flatten into their enclosing plane
    # for now).
    getter? compositing_layers = false

    # Reused across frames by `#composite_planes` to bucket this frame's layer
    # widgets by `{z-index, layer opacity}`. Clearing the member arrays each
    # frame (rather than `Array#group_by`, which allocates a fresh `Hash` plus
    # one `Array` per z-level every frame) keeps a steady-state layered UI
    # allocation-free. Keyed by opacity as well as z: opacity is applied at
    # fold time per plane, so two independent same-z roots with differing
    # opacity must fold separately, or the first-collected root dictates every
    # sibling's translucency.
    @plane_buckets = {} of {Int32, Float64} => Array(Widget)

    # Reused list of this frame's non-empty bucket keys as
    # `{z, first-appearance-seq, opacity}`, sorted in place — folds ascend by z
    # and stay insertion-stable within a z (the seq breaks ties, so same-z
    # opacity groups fold in collection order).
    @sorted_zs = [] of {Int32, Int32, Float64}

    # Defers *el* (a z-indexed widget) to its plane instead of painting inline.
    def defer_layer(el : Widget) : Nil
      @layer_widgets << el
    end

    # Returns the plane for layer *z*, creating it (and sizing it to the screen)
    # on first use; resizes an existing one if the screen has changed size.
    def plane(z : Int32) : Plane
      pl = @planes[z] ||= Plane.new(z, awidth, aheight)
      pl.resize awidth, aheight
      pl
    end

    # The plane the cell buffer is redirected to (`#with_render_target`).
    @target_plane : Plane? = nil

    # Runs *block* with the cell buffer temporarily redirected to *pl*, so a
    # widget's ordinary `screen.cell_rows[...]` writes land in a plane instead of
    # the base. Restores the base buffer afterward (the plane is then composited).
    private def with_render_target(pl : Plane, &)
      saved = @lines
      @lines = pl.cells
      @target_plane = pl
      begin
        yield
      ensure
        @lines = saved
        @target_plane = nil
      end
    end

    # Renders each of *members* into *pl*'s own buffer with `compositing` set
    # for the duration, so each layer widget paints opaquely into the plane
    # (render-time opacity self-blend suppressed); the layer's translucency is
    # applied once at fold time as the plane's opacity. The caller manages
    # `@compositing_layers` around this.
    private def render_members_into_plane(pl : Plane, members : Enumerable(Widget)) : Nil
      with_render_target(pl) do
        members.each do |el|
          # A layer member is collected during the base walk but painted here,
          # after it, so a widget can be destroyed in between (a popup `Menu`
          # closed from a handler a later sibling's render fired), leaving a
          # stale entry. Painting it would raise out of `coords`'s
          # `parent_or_window` and, on the render fiber, take rendering down for
          # good. A detached widget has nothing to paint anyway.
          next unless el.window?
          el.compositing = true
          el.paint
          el.compositing = false
        end
      end
    end

    # The plane a `Widget#local_layer?` widget renders into (see
    # `#paint_local_layer`), separate from the z-keyed planes: those may be
    # carried over between frames by the damage engine, so a fold in the
    # middle of the base pass must not clear one of them.
    @local_plane : Plane?

    # Paints *el* — a `Widget#local_layer?` widget with a `z_index` — as a
    # layer folded over the base buffer right now, where a window-level layer
    # would wait for `#composite_planes`: it renders into its own plane (so
    # its `opacity` reads as the layer's translucency, as for any layer root)
    # and that plane is composited onto the base at once, over what *el*'s
    # parent and earlier siblings painted and under whatever paints later. A
    # scroll area's bound scroll bar takes this path, so a sibling raised above
    # the area — a modal dialog — covers the bar like any other part of it. The
    # frame counts as an effect for the damage engine, exactly as a plane did
    # for it before: the fold is a composite the selective path does not model.
    def paint_local_layer(el : Widget) : Nil
      pl = @local_plane ||= Plane.new(0, awidth, aheight)
      pl.resize awidth, aheight
      pl.clear
      pl.opacity = el.style.opacity? || 1.0
      @compositing_layers = true
      begin
        @plane_junction_stops.clear
        render_members_into_plane pl, {el}
        if @border_junctions && !@plane_junction_stops.empty?
          Junctions.merge pl.cells, @plane_junction_stops, awidth, @junction_contrast, ascii: glyph_tier.ascii?
        end
        pl.composite_onto @lines
      ensure
        @compositing_layers = false
      end
      note_effect
    end

    # Renders every layered widget collected this frame (any widget, at any
    # nesting depth, that declares `style.z_index`) into its plane, then
    # composites the planes over the base buffer bottom-to-top. A no-op —
    # zero allocation — when nothing declared a z-index.
    private def composite_planes
      return if @layer_widgets.empty?

      @compositing_layers = true
      begin
        # Bucket this frame's layer widgets by {z-index, opacity} into the
        # reused arrays, then composite bottom-to-top (ascending z;
        # insertion-stable within a z via the seq recorded on first
        # appearance). Equivalent to a `group_by` + `keys.sort` but without
        # their per-frame allocations. Empty buckets (a key with widgets on a
        # previous frame but none now) are skipped, matching `group_by`'s
        # never-empty groups.
        @plane_buckets.each_value &.clear
        @sorted_zs.clear
        @layer_widgets.each do |el|
          z = el.style.z_index.not_nil! # ameba:disable Lint/NotNil
          opacity = el.style.opacity? || 1.0
          bucket = (@plane_buckets[{z, opacity}] ||= [] of Widget)
          # First member this frame: record the key (seq = this frame's
          # first-appearance order, so same-z groups stay collection-ordered).
          @sorted_zs << {z, @sorted_zs.size, opacity} if bucket.empty?
          bucket << el
        end
        # Opacity is tweened per frame by transitions/animations, so a fading
        # z-indexed widget mints a near-unique {z, opacity} key every frame;
        # without pruning, stale empty entries (this frame's bucket never
        # touched) would accumulate in @plane_buckets forever. Reused (i.e.
        # non-empty) keys survive this pass untouched.
        @plane_buckets.reject! { |_k, v| v.empty? }

        @sorted_zs.sort!

        @sorted_zs.each do |(z, _seq, opacity)|
          members = @plane_buckets[{z, opacity}]
          pl = plane(z)
          pl.clear
          # The layer's translucency is applied once, here, as the plane's
          # opacity (this group's `opacity`); the widget paints opaquely into
          # the plane (render-time self-blend suppressed while `#compositing`).
          # Same-z groups with different opacity reuse the same plane buffer
          # sequentially (cleared between folds), each with its own opacity.
          pl.opacity = opacity
          @plane_junction_stops.clear
          render_members_into_plane pl, members
          # Join overlapping overlay borders (e.g. a menu chain) on the plane's
          # own buffer before compositing down. The plane holds only the overlay
          # widgets' cells (everything else transparent), so docking here can't
          # reach into the base content the overlay floats over and produce
          # stray junctions where a popup overlaps a widget below it.
          if @border_junctions && !@plane_junction_stops.empty?
            Junctions.merge pl.cells, @plane_junction_stops, awidth, @junction_contrast, ascii: glyph_tier.ascii?
          end
          pl.composite_onto @lines
        end
      ensure
        @compositing_layers = false
      end
    end

    # Docks (joins) all line-drawing characters that cross or meet on the rows
    # collected in `@junction_stops` this frame.
    protected def apply_junctions
      Junctions.merge @lines, @junction_stops, awidth, @junction_contrast, ascii: glyph_tier.ascii?
    end

    # Drives an animation from its own fiber: repeatedly invoke *block*,
    # `update`, then sleep *interval*, until the program exits.
    #
    # Collapses the usual boilerplate —
    #
    # ```
    # spawn do
    #   loop do
    #     # ...mutate widgets...
    #     screen.update
    #     sleep 0.1.seconds
    #   end
    # end
    # ```
    #
    # into `screen.every(0.1.seconds) { # ...mutate widgets... }`. The render
    # happens after each block call, so the body only needs to update state.
    #
    # Delegates to `Timer.every` (plus the render via `#update`), so it
    # returns the already-started `Timer` driving the loop — the caller can
    # `#stop` it, and the block is handed it too, letting a repeater stop
    # itself: `screen.every(35.milliseconds) { |t| t.stop if done? }`. With
    # *times*, it stops by itself after that many calls. Phase-locking that
    # keeps the period at *interval* regardless of work cost lives in
    # `FrameClock`.
    def every(interval : Time::Span, *, times : Int32? = nil, &block : Timer ->) : Timer
      Timer.every(interval, times: times) do |t|
        block.call t
        update
      end
    end

    # One-shot timer (`QTimer::singleShot` analog): invokes *block* once, after
    # *span* has elapsed, then stops itself. Delegates to `Timer.single_shot`
    # (plus a render after the block), returning the already-started `Timer`
    # so the caller can `#stop` it to cancel before it fires.
    def after(span : Time::Span, &block : ->) : Timer
      Timer.single_shot(span) do
        block.call
        update
      end
    end

    # Builds and flushes one frame synchronously, on the calling fiber ↔
    # `QWidget::repaint()`; the coalesced, any-fiber counterpart is `#update`.
    # Sets `#in_render?` for the duration so the state-changing setters a
    # layout runs during the frame don't ring the render doorbell from inside
    # the frame they are part of — see `#request_frame`.
    def repaint : Nil
      @in_render = true
      @in_render_fiber = Fiber.current
      begin
        _render_frame
      ensure
        @in_render = false
        @in_render_fiber = nil
      end
    end

    # The color depth and the hyperlink policy the last frame was drawn
    # with, so `_render_frame` sees one changed at run time and redraws
    # everything (0: no frame yet).
    @_drawn_ncolors = 0
    @_drawn_light = false
    @_drawn_links : Bool? = nil

    # The scene-wide settings the last frame was composited with: light, glyph
    # tier, octants and window padding (nil: no frame yet).
    @_painted_scene : {Light, Glyphs::Tier, Bool, Int32, Int32, Int32, Int32}? = nil

    private def _render_frame
      t1 = Time.instant

      # The cell buffers follow the device size through the resize path; a size
      # set directly (`#width=`/`#height=`) or a sibling's resize of a shared
      # device changes it without one, and a frame composited into stale-sized
      # buffers would be clipped to the old size or leave its old rows behind.
      realloc unless aheight <= 0 || buffers_match_device?

      # Damage tracking (opt-in) needs to know if styling changed broadly this
      # frame; a stylesheet/cascade change can restyle unrelated widgets, so
      # force a full re-composite. Must run BEFORE `apply_stylesheet_if_dirty`,
      # which clears the dirty flag.
      if @optimization.damage_tracking? && css_dirty?
        damage_force_full
      end

      # So does a change of a scene-wide setting widgets paint by: it marks no
      # widget dirty, whichever way it was made (a window setter, the shared
      # device's own, an in-place write to the padding).
      pad = @padding
      scene = {@light, glyph_tier, glyph_octants?, pad.left, pad.top, pad.right, pad.bottom}
      if @_painted_scene != scene
        @_painted_scene = scene
        damage_force_full
      end

      # A change of output color depth since the last frame (`colors.depth`
      # set at run time, re-resolved by `#color_count`) reduces every color
      # differently, so every cell must reach the wire again: the diff against
      # what the terminal shows would otherwise re-emit only the cells whose
      # content changed, leaving the rest in the old depth.
      # Likewise the hyperlink policy (`#hyperlinks`, `render.hyperlinks`):
      # OSC 8 is emitted with a cell, so switching it on or off reaches the
      # links already on screen only through a full re-emission. And the
      # terminal's polarity (`#light_terminal?`), which the monochrome depth
      # maps every cell against: the OSC 11 answer arrives after the first
      # frames, and the cells drawn before it are mapped the other way.
      ncolors = color_count
      links = hyperlinks?
      light = light_terminal?
      if @_drawn_ncolors != ncolors || @_drawn_links != links || @_drawn_light != light
        @_drawn_ncolors = ncolors
        @_drawn_links = links
        @_drawn_light = light
        # The buffer holds the frame as it is; only the terminal's copy is
        # stale, so poisoning it is all it takes (it also marks the rows).
        invalidate_region 0, width, 0, height
      end

      # Resolve CSS styling (no-op unless a stylesheet is set and dirty) before
      # widgets read their styles for this frame.
      apply_stylesheet_if_dirty

      # Inline auto-grow: resize the region to fit its content before compositing
      # so widgets lay out at the new height (no-op unless `auto_grow`).
      autogrow_reflow

      emit Crysterm::Event::PreRender

      @junction_stops.clear

      # Reset the effect detector for this frame.
      @frame_used_effects = false

      # Compositing: either the selective damage path (when enabled and its
      # preconditions hold) or a full re-composite, which clears the whole
      # in-memory cell buffer and re-renders every widget from scratch.
      #
      # The full clear is required for correct alpha blending: alpha widgets
      # blend into whatever is already in `@lines`, so without it each frame
      # would blend on top of the previous frame's already-blended value and a
      # semi-transparent field would creep toward full saturation. It also
      # avoids needing `clear_region` calls wherever an element was last frame.
      # It's cheap on the wire: `clear_region`/`fill_region` only mark a line
      # dirty when a cell actually changes, and `draw` still diffs every cell
      # against `@flushed_lines`. The damage path replaces the whole-buffer clear with
      # region-aware clears of just the changed subtrees, but only when it can
      # prove output-equivalence.
      if @optimization.damage_tracking?
        damage_composite
      else
        damage_full_composite
      end

      emit Crysterm::Event::Composited

      # Only split the frame clock into its render/draw/flush parts when someone
      # actually reads the figures. A `Widget::FPS` overlay (or a benchmark) arms
      # `@metrics_observed` the first time it reads a metric getter — including
      # during the composite just above — so from that frame on we take the full
      # split; otherwise the intermediate `Time.instant` reads (and the divisions
      # at the end) are skipped, leaving just the `t1`/`t3` pair.
      observed = @metrics_observed
      t2 = observed ? Time.instant : t1

      # `draw` composites an artificial cursor at the tracked caret position,
      # so with one the caret is placed before the diff, against the boxes the
      # composite just laid down, rather than after the flush as for a
      # hardware cursor (below).
      caret_placed = active_cursor.artificial?
      focused.try &._update_cursor(rendered: true) if caret_placed

      # Diff + encode this frame into the output buffers (no terminal write —
      # that's `flush_frame` below, timed separately).
      draw flush: false

      t_draw = observed ? Time.instant : t1

      # Write the built frame to the terminal. Timed separately from `draw` so
      # the CPU-bound diff/encode and the (blocking, backpressure-prone) tty
      # write each get their own figure.
      flush_frame

      t_flush = observed ? Time.instant : t1

      # Reposition the caret now that the frame is painted and every focused
      # widget's `@lpos` is fresh — `rendered: true` reuses that just-painted box
      # (see `_update_cursor`). Only text-editing widgets implement it; others are
      # a no-op.
      #
      # Only the cursor is repositioned here. A focus *event* is NOT emitted:
      # `Event::FocusIn` denotes a focus *change*, fired once when focus actually
      # moves. Re-emitting it every frame would fire all its side effects per
      # render — a `Terminal` reporting focus-in (`\e[I`) to its child PTY, an
      # `input_on_focus` widget re-entering `read_input`, menu/completer
      # handlers re-running — none of which the cursor workaround needs.
      focused.try do |focused_widget|
        focused_widget._update_cursor(rendered: true) unless caret_placed

        # A focus change may have scrolled its ancestor against stale geometry
        # (see `_focus`). Now that this frame resolved the real boxes, re-run
        # the scroll-into-view once; on an actual correction the scheduled
        # render paints it next frame. Steady-state frames skip this entirely.
        if @focus_visibility_dirty
          @focus_visibility_dirty = false
          if el = focused_widget.parent.try &.first_self_or_ancestor &.scrollable?
            schedule_render if el.ensure_widget_visible focused_widget
          end
        end
      end

      @renders += 1

      emit Crysterm::Event::Rendered
      # The listeners above have consulted `#overdrawn?` for this frame.
      reset_overdraw

      # Record this frame's performance figures — only when observed (see the
      # split-clock note above). The arithmetic feeds the metric getters, which
      # nothing reads unless a `Widget::FPS` overlay or benchmark is present.
      if observed
        t3 = Time.instant

        @render_ns_last = (t2 - t1).total_nanoseconds.to_i64
        @draw_ns_last = (t_draw - t2).total_nanoseconds.to_i64
        @flush_ns_last = (t_flush - t_draw).total_nanoseconds.to_i64
        @render_rate = per_second 1, (t2 - t1).total_seconds
        @draw_rate = per_second 1, (t_draw - t2).total_seconds
        @flush_rate = per_second 1, (t_flush - t_draw).total_seconds
        @frame_rate = per_second 1, (t3 - t1).total_seconds
        @throughput = per_second @last_draw_bytes, (t3 - t1).total_seconds

        # Sustained, wall-clock throughput: this frame's bytes over the real
        # interval since the previous frame started (idle gap included). Skipped
        # on the first frame, with no previous start to measure from.
        if prev = @last_frame_start
          @throughput_actual = per_second @last_draw_bytes, (t1 - prev).total_seconds
        end
      end

      # Always updated (independently of observation) so that when an observer
      # arms mid-run, the next frame has a valid previous-start to measure from.
      @last_frame_start = t1
    end

    # Backing instance for `#last_rendered_position`, refreshed in place on every
    # call. This sits on the geometry hot path — every `awidth`/`aleft`
    # resolution of a top-level widget lands here, many times per widget per
    # frame — so a fresh `RenderedGeometry` per call would allocate right in the
    # middle of it.
    @last_rendered_geometry = RenderedGeometry.new

    # The window's rendered rectangle, reported exactly like a widget's, so that
    # `Widget#aleft` and friends can resolve against `parent_or_window` without
    # caring whether the parent is a `Widget` or the `Window` itself.
    #
    # The window always spans the full device from (0, 0), so these values are
    # derived rather than recorded — it is never "unrendered", and there is no
    # nilable counterpart to `Widget#last_rendered_position?`.
    #
    # Returns a **shared instance that is mutated on the next call** (the same
    # contract as `Widget#last_rendered_position`, which hands back its live
    # `@lpos`): read the values, never retain the object.
    def last_rendered_position : RenderedGeometry
      g = @last_rendered_geometry
      w = awidth
      h = aheight
      g.xi = 0
      g.xl = w
      g.yi = 0
      g.yl = h
      g.aleft = 0
      g.atop = 0
      g.aright = 0
      g.abottom = 0
      g.awidth = w
      g.aheight = h
      g.ileft = ileft
      g.itop = itop
      g.iright = iright
      g.ibottom = ibottom
      g
    end
  end
end
