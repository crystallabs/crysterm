module Crysterm
  module Mixin
    # Shared carry-up/down body for `#minimum=`/`#maximum=` (Qt's
    # `setMinimum`/`setMaximum`): written purely against the includer's own
    # `#minimum`/`#maximum` getters and `#set_range`, so the identical body
    # works unmodified whether the includer is generic (`RangedValue(T)`) or
    # not (`PercentRange`) — plain duck typing, no cross-generic module
    # trickery needed.
    module RangeBounds
      # Sets the lower bound (Qt's `setMinimum`), re-clamping the value into
      # range and emitting the range-change signal on an actual change (via
      # the includer's own `#set_range`).
      #
      # As in Qt, a new minimum above the current maximum carries the maximum
      # up with it (range collapses to the single value `v`) rather than
      # inverting.
      def minimum=(v)
        set_range v, Math.max(v, maximum)
        minimum
      end

      # Sets the upper bound (Qt's `setMaximum`), re-clamping the value into
      # range and emitting the range-change signal on an actual change (via
      # the includer's own `#set_range`).
      #
      # As in Qt, a new maximum below the current minimum carries the minimum
      # down with it (range collapses to the single value `v`) rather than
      # inverting.
      def maximum=(v)
        set_range Math.min(v, minimum), v
        maximum
      end
    end

    # `#range=`/`#span`: the two `RangedValue`-generic fragments shared with
    # `Widget::ProgressBar`, which can't include the rest of
    # `RangedValue` (its `complete:`-gated `Event::Completed` doesn't fit
    # `#value=`'s single clamp-and-emit body) but includes this narrower
    # module directly for these two. Written purely against the includer's
    # own `#minimum`/`#maximum`/`#set_range`.
    module RangeSpan(T)
      # Sets the inclusive `[minimum, maximum]` range from a `Range` (Qt's
      # `setRange`). An exclusive range (`begin...end`) covers `begin..end -
      # 1`, matching Crystal's own `Range` semantics. A degenerate empty
      # exclusive range (`n...n`) collapses to the single value `n` instead of
      # inverting.
      def range=(r : ::Range(T, T)) : ::Range(T, T)
        max = r.exclusive? ? Math.max(r.begin, r.end - 1) : r.end
        set_range r.begin, max
        r
      end

      # Size of the value range (`maximum - minimum`), never negative.
      protected def span : T
        {% if T == Int32 %}
          # A full-span integer range (e.g. `Int32::MIN..Int32::MAX`)
          # overflows `maximum - minimum` in Int32, so widen the subtraction
          # and clamp back into range.
          (maximum.to_i64 - minimum).clamp(0_i64, Int32::MAX.to_i64).to_i
        {% else %}
          Math.max(T.zero, maximum - minimum)
        {% end %}
      end
    end

    # Shared bounded-range value behavior for numeric controls: a `#value` kept
    # within `[#minimum, #maximum]` (clamped, or wrapped when `#wrapping?`),
    # stepped by `#single_step`, emitting a value-change signal only on an actual change.
    #
    # Generic over the numeric type *T*: integer controls include
    # `RangedValue(Int32)`, float ones `RangedValue(Float64)`. Because the two
    # signals are distinct types, they route through the overridable
    # `#emit_value_change`/`#emit_range_change` hooks, defaulting to the `Int32`
    # `Event::ValueChanged`/`Event::RangeChanged`.
    module RangedValue(T)
      include RangeBounds
      include RangeSpan(T)

      @minimum : T = T.zero
      @maximum : T = T.zero
      @value : T = T.zero
      @single_step : T = T.zero

      # Current lower/upper bounds of the value range.
      def minimum : T
        @minimum
      end

      # :ditto:
      def maximum : T
        @maximum
      end

      # `#minimum=`/`#maximum=` (the Qt carry-up/down setters) come from
      # `RangeBounds`, included above.

      # Qt's `singleStep`: the amount a single line-step (arrow key, wheel notch)
      # moves the value by. Constructors take it as `single_step:` — the
      # Qt-parity spelling, and the only one they accept.
      def single_step : T
        @single_step
      end

      # :ditto:
      def single_step=(v : T) : T
        @single_step = v
      end

      # Whether stepping past a bound wraps around to the other end. Qt spells
      # it `wrapping` on both `QAbstractSpinBox` and `QDial`.
      property? wrapping : Bool = false

      # Current value, within `[#minimum, #maximum]`.
      def value : T
        @value
      end

      # Sets the value — wrapping when `#wrapping?`, otherwise clamping into range.
      # On an actual change it runs `#on_value_changed`, emits the value-change
      # signal (via `#emit_value_change`), and repaints.
      def value=(v : T) : T
        if wrapping? && @maximum > @minimum
          if v > @maximum
            v = @minimum
          elsif v < @minimum
            v = @maximum
          end
        end
        # Sanitize non-finite input at ingestion for float instantiations: NaN
        # survives `clamp` (every comparison with NaN is false) and never equals
        # `@value`, so it would store, render "nan", and re-fire the change event
        # on every step. No-op for the Int32 includers. Mirrors
        # `PercentRange#assign_completable`'s reject-as-no-op convention.
        {% unless T < Int %} v = @minimum unless v.finite? {% end %}
        v = v.clamp(@minimum, @maximum)
        return v if v == @value
        @value = v
        on_value_changed
        emit_value_change
        update!
        @value
      end

      # Steps the value up by *by* (defaults to one `#single_step`), saturating
      # to the bound on overflow. Internal engine behind `#step_up`/`#step_by`.
      protected def step_value_up(by : T = @single_step)
        self.value = settle_step(@value + by)
      rescue OverflowError
        # `@value + by` exceeded T's representable range (e.g. Up at
        # `maximum: Int32::MAX`). Saturate to the bound (Qt behavior) rather than
        # let the exception escape and kill the key/render fiber; a wrapping
        # control wraps to the opposite bound, as an in-range overshoot would.
        step_overflow_saturate(by >= T.zero)
      end

      # Steps the value down by *by* (defaults to one `#single_step`), saturating
      # to the bound on overflow. Internal engine behind `#step_down`/`#step_by`.
      protected def step_value_down(by : T = @single_step)
        self.value = settle_step(@value - by)
      rescue OverflowError
        step_overflow_saturate(by < T.zero)
      end

      # Overridable hook adjusting the result *v* of a step before it is assigned.
      # Returns it as is by default.
      protected def settle_step(v : T) : T
        v
      end

      # Steps the value by *steps* line-steps (Qt's `QAbstractSpinBox#stepBy`),
      # saturating/wrapping exactly as `#step_up`/`#step_down` do. Negative
      # *steps* move down.
      def step_by(steps : Int32) : Nil
        return if steps == 0
        steps > 0 ? step_value_up(@single_step * steps) : step_value_down(@single_step * -steps)
      rescue OverflowError
        # `@single_step * steps` overflowed T before the step could saturate it; the
        # direction is all that survives, which is enough.
        step_overflow_saturate(steps > 0)
      end

      # Steps the value up/down by one `#single_step` (Qt's
      # `QAbstractSpinBox#stepUp`/`#stepDown`). See `#step_by`.
      def step_up : Nil
        step_value_up
      end

      # :ditto:
      def step_down : Nil
        step_value_down
      end

      # Overflow fallback for the steppers: jump to the bound the
      # step was heading for (`upward`), or the opposite one when wrapping.
      private def step_overflow_saturate(upward : Bool) : T
        if wrapping? && @maximum > @minimum
          self.value = upward ? @minimum : @maximum
        else
          self.value = upward ? @maximum : @minimum
        end
      end

      # Size of the value range (`maximum - minimum`), never negative. Public
      # spelling of the (protected) `RangeSpan#span` this mixin includes.
      def value_span : T
        span
      end

      # Constructor-time range+value initialiser: stores a non-inverted range and a
      # clamped value *directly* (no `Event::RangeChanged`/`ValueChanged` — nothing
      # is listening during construction). Call from a subclass constructor so the
      # "never store an inverted range" guard — which `#value=`/`#value_span`/the
      # percent helpers all assume — can't be forgotten.
      protected def init_range(min : T, max : T, value : T? = nil) : Nil
        @minimum = min
        @maximum = Math.max(min, max)
        @value = (value || @minimum).clamp(@minimum, @maximum)
      end

      # Handles a mouse-wheel notch on a ranged control: wheel-up steps the
      # value up by `#single_step`, wheel-down steps it down. Accepts *e* and returns
      # `true` when the event was a wheel notch (so callers can `next`).
      #
      # `invert: true` swaps the two (wheel-up decrements) — a vertical
      # `ScrollBar`, whose value grows downward, wants that. A horizontal wheel
      # is not affected: right steps up and left steps down, as in Qt.
      def ranged_wheel(e : ::Crysterm::Event::Mouse, *, invert : Bool = false) : Bool
        if e.action.wheel_up?
          invert ? step_value_down : step_value_up
          e.accept
          true
        elsif e.action.wheel_down?
          invert ? step_value_up : step_value_down
          e.accept
          true
        elsif e.action.wheel_right?
          step_value_up
          e.accept
          true
        elsif e.action.wheel_left?
          step_value_down
          e.accept
          true
        else
          false
        end
      end

      # Handles the shared stepping keys: Right (and `l`) steps up, Left (and `h`)
      # steps down, Up/Down (and `k`/`j`) and Page Up/Down step the vertical axis,
      # and Home/End jump to the bounds. Accepts *e* and returns `true` when a key
      # was handled; stepping routes through `#value=`, which repaints only on a
      # real change.
      #
      # `invert: true` flips only the *vertical* keys (Up/Down, PageUp/PageDown,
      # `k`/`j`) so a scroll bar's up-arrow decreases the value while its
      # left/right stay conventional.
      protected def ranged_step_key(e : ::Crysterm::Event::KeyPress, *, invert : Bool = false) : Bool
        case e.key
        when Tput::Key::Right
          step_value_up
        when Tput::Key::Left
          step_value_down
        when Tput::Key::Up
          invert ? step_value_down : step_value_up
        when Tput::Key::Down
          invert ? step_value_up : step_value_down
        when Tput::Key::PageUp
          invert ? step_value_down(page_step) : step_value_up(page_step)
        when Tput::Key::PageDown
          invert ? step_value_up(page_step) : step_value_down(page_step)
        when Tput::Key::Home
          self.value = @minimum
        when Tput::Key::End
          self.value = @maximum
        else
          case e.char
          when 'l' then step_value_up
          when 'h' then step_value_down
          when 'k' then invert ? step_value_down : step_value_up
          when 'j' then invert ? step_value_up : step_value_down
          else
            return false
          end
        end
        e.accept
        true
      end

      # Sets both bounds at once (Qt's `setRange(min, max)`). On an actual change
      # it runs `#on_range_changed`, emits the range-change signal (via
      # `#emit_range_change`), re-clamps the current value into the new range
      # (which may emit a value change), and repaints. No-op when neither bound
      # moves.
      def set_range(min : T, max : T) : Nil
        # Never store an inverted range: `#value=`/`#value_span`/the percent
        # helpers all assume `min <= max`. Mirrors Qt's `setRange`, where a max
        # below min collapses the range to `min`.
        # Reject non-finite bounds as a no-op for float instantiations: NaN would
        # pass the inversion and no-op guards below (all NaN comparisons false) and
        # get stored, wedging clamp/stepping. No-op for the Int32 includers.
        # Matches the shared reject-as-no-op convention.
        {% unless T < Int %} return unless Crysterm.all_finite?(min, max) {% end %}
        max = min if max < min
        return if min == @minimum && max == @maximum
        @minimum = min
        @maximum = max
        on_range_changed
        emit_range_change
        # Pre-clamp so a `#wrapping?` control clamps on a range change instead of
        # wrapping to the opposite bound: an out-of-range `@value` would trip
        # `#value=`'s wrap branch.
        self.value = @value.clamp(@minimum, @maximum)
        update!
      end

      # `#range=` (the `Range`-based `#set_range` sugar) comes from
      # `RangeSpan(T)`, included above.

      # Overridable hook run (before the range-change signal) whenever `#minimum`
      # or `#maximum` actually changes. No-op by default.
      protected def on_range_changed
      end

      # Overridable hook run (before the value-change signal) whenever the value
      # actually changes. No-op by default.
      protected def on_value_changed
      end

      # Emits the value-change signal on an actual change. Defaults to the `Int32`
      # `Event::ValueChanged`; a `Float64` control overrides it to emit
      # `Event::DoubleValueChanged`. A hook rather than a plain `emit` because the
      # two events are distinct types, which would not type-check across both `T`
      # instantiations.
      protected def emit_value_change : Nil
        emit Crysterm::Event::ValueChanged, @value
      end

      # Emits the range-change signal on an actual change, routed to whichever
      # event this instantiation owns: `Event::RangeChanged` (`Int32`) or
      # `Event::DoubleRangeChanged` (`Float64`), mirroring the
      # `ValueChanged`/`DoubleValueChanged` pair. A hook rather than a plain
      # `emit` so a widget with a different range protocol can still override.
      protected def emit_range_change : Nil
        {% if T == Float64 %}
          emit Crysterm::Event::DoubleRangeChanged, @minimum, @maximum
        {% else %}
          emit Crysterm::Event::RangeChanged, @minimum, @maximum
        {% end %}
      end

      # Subscribes *block* to the value-change signal (Qt-style block-signal
      # sugar, mirroring `AbstractButton#on_clicked`/
      # `ComboBox#on_current_index_changed`); returns the `Subscription` so the
      # caller can disconnect. Routes to whichever event this instantiation
      # actually emits — `Event::ValueChanged` (`Int32`) by default,
      # `Event::DoubleValueChanged` (`Float64`) for a `Float64` includer such
      # as `DoubleSpinBox` (which overrides `#emit_value_change` accordingly)
      # — mirroring `#emit_value_change`'s own per-instantiation routing so
      # the block always receives *T*, never a mismatched payload type.
      def on_value_changed(&block : T ->) : ::EventHandler::Subscription
        # Rebind to a plain local first: a nested block closing directly over
        # the `&block`-declared parameter, inside a top-level `{% if %}` that
        # spans the whole method body, trips a Crystal macro-expansion bug
        # ("undefined local variable 'block'") — the rebind sidesteps it.
        blk = block
        {% if T == Float64 %}
          on(::Crysterm::Event::DoubleValueChanged) { |e| blk.call e.value }
        {% else %}
          on(::Crysterm::Event::ValueChanged) { |e| blk.call e.value }
        {% end %}
      end

      # :ditto: — present-tense spelling, kept as an alias of the
      # past-tense canonical (sugar names mirror their event names).
      def on_value_change(&block : T ->) : ::EventHandler::Subscription
        on_value_changed(&block)
      end
    end

    # Float-valued range helpers for read-only meter widgets, which keep a
    # `Float64` `[minimum, maximum]` range. Provides a `#span` that never reports
    # zero (keeping divisions safe; an empty range simply renders empty), a
    # `#percent_of` that maps a value onto a `0..100` percentage of that range,
    # and the shared `#value=` body `#assign_completable`.
    module PercentRange
      # `#minimum=`/`#maximum=` (the Qt carry-up/down setters) come from
      # `RangeBounds` — identical body to `RangedValue(T)`'s, since
      # both are written purely against `#minimum`/`#maximum`/`#set_range`.
      include RangeBounds

      # Size of the value range (`maximum - minimum`), never zero.
      def span : Float64
        s = maximum - minimum
        s <= 0 ? 1.0 : s
      end

      # *value*'s position in `[minimum, maximum]` as a `0..100` percentage.
      def percent_of(value : Float64) : Float64
        s = span
        ratio = if s.finite?
                  (value - minimum) / s
                else
                  # The range is wider than `Float64::MAX`: halve the operands so
                  # the differences stay finite.
                  (value * 0.5 - minimum * 0.5) / (maximum * 0.5 - minimum * 0.5)
                end
        ratio.nan? ? 0.0 : (ratio * 100).clamp(0.0, 100.0)
      end

      # Sanitizes a `#set_range` request against the current range, centralizing
      # the finite-guard + inversion-collapse + no-op-compare the float meters
      # share (the reject-as-no-op convention). Returns `nil` to signal a
      # no-op — a non-finite bound (rejected outright, keeping the previous
      # range), or a range identical to the current `#minimum`/`#maximum` — and
      # the sanitized `{min, max}` (a `max < min` collapsed up to `min`)
      # otherwise. The caller stores the pair and runs its own per-widget
      # value-clamp and repaint.
      def normalize_range(min : Float64, max : Float64) : {Float64, Float64}?
        return unless Crysterm.all_finite?(min, max)
        max = min if max < min
        return if min == minimum && max == maximum
        {min, max}
      end

      # Constructor-time bound sanitizer: neutralizes a non-finite *min*/*max*
      # before they're ever stored, mirroring `#set_range`'s reject-outright
      # guard (a NaN bound would survive `max < min` and every later `clamp`,
      # then crash the render fiber on `.round.to_i`). Unlike `set_range`
      # (which rejects a bad call outright and keeps the previous range), a
      # constructor has no previous range to fall back to, so a non-finite
      # `min` collapses to `0.0` and a non-finite `max` collapses to `min`.
      # `max < min` still collapses `max` up to `min`, as `set_range` does.
      # Call before any value sanitization that assumes a finite `minimum`.
      protected def sanitize_range(min : Float64, max : Float64) : {Float64, Float64}
        min = 0.0 unless min.finite?
        max = min unless max.finite?
        max = min if max < min
        {min, max}
      end

      # Coerces a non-finite `#value` input to *floor* (default `#minimum`) at
      # ingestion: NaN survives every later `clamp` (comparisons with NaN are
      # false) and would crash the render fiber on `.round.to_i`. The value-side
      # counterpart of `#sanitize_range`. Public (not `protected`) because
      # `GaugeList::Item#value=` calls it across an unrelated type, passing its
      # own *floor* since the owning list may be `nil`.
      def sanitize_value(v : Float64, floor : Float64 = minimum) : Float64
        v.finite? ? v : floor
      end

      # Shared `#value=` body for a read-only `Float64` meter: clamps *v* into
      # `[minimum, maximum]`, and on an actual change stores it, emits
      # `Event::DoubleValueChanged`, emits `Event::Completed` upon reaching
      # `#maximum` (only when the range is non-empty, so an empty
      # `minimum == maximum` bar never "completes"), then runs the widget's own
      # post-change block. Block-yielding, so it allocates no `Proc`. Returns the
      # stored value.
      protected def assign_completable(v : Number, &) : Float64
        v = v.to_f
        # Sanitize non-finite input at ingestion: NaN survives `clamp` (every
        # comparison with NaN is false) and later `NaN.round.to_i` raises
        # OverflowError inside the render fiber, killing it.
        v = sanitize_value(v)
        v = v.clamp(minimum, maximum)
        return v if v == @value
        @value = v
        emit Crysterm::Event::DoubleValueChanged, @value
        emit Crysterm::Event::Completed if @value == maximum && maximum > minimum
        yield
        @value
      end
    end
  end
end
