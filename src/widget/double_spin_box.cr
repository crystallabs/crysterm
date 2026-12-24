require "./abstract_spin_box"
require "../mixin/ranged_value"
require "../mixin/spinbox_editing"

module Crysterm
  class Widget
    # Floating-point spin box, modeled after Qt's `QDoubleSpinBox`.
    #
    # Like `Widget::SpinBox` but the `#value`, `#minimum`, `#maximum` and
    # `#single_step` are `Float64`, and the displayed number is rounded to
    # `#decimals` places.
    # The value steps with Up/Down (or the wheel) and can be typed directly
    # (digits, one `.`, and a leading `-` when negatives are in range); Enter
    # commits, Escape/blur discards. Emits `Event::DoubleValueChanged` on change.
    #
    # <!-- widget-examples:capture v1 -->
    # ![DoubleSpinBox screenshot](../../tests/widget/double_spinbox/double_spinbox.5s.apng)
    # <!-- /widget-examples:capture -->
    class DoubleSpinBox < AbstractSpinBox
      # Range/value behavior (`#minimum`/`#maximum`/`#value`/`#single_step`/`#wrapping?`,
      # `#step_up`/`#step_down`, `#set_range`), in `Float64`.
      include Mixin::RangedValue(Float64)

      # Edit buffer, key dispatch, wheel/blur wiring, `#text`/`#commit_edit`/…
      include Mixin::SpinBoxEditing

      # Number of fractional digits shown (Qt's `QDoubleSpinBox#decimals`).
      # Never negative — a negative count would make the `"%.*f"` format string
      # malformed and crash; Qt likewise clamps `setDecimals` at 0.
      getter decimals : Int32 = 2

      # Cached `"%.<decimals>f"` format string, rebuilt only when `#decimals`
      # changes rather than per value change in `#formatted_value`.
      @fmt : String = "%.2f"

      def decimals=(d : Int32) : Int32
        @decimals = Math.max(d, 0)
        @fmt = "%.#{@decimals}f"
        update_content
        @decimals
      end

      def initialize(
        value : Float64? = nil,
        @minimum = 0.0,
        @maximum = 100.0,
        single_step : Float64? = nil,
        decimals = 2,
        @prefix = "",
        @suffix = "",
        @editable = true,
        wrapping = false,
        **input,
      )
        # `single_step:` is the Qt-parity spelling and the only one accepted.
        @single_step = single_step || 1.0

        super **{keys: true}.merge(input)

        @decimals = Math.max(decimals, 0)
        @fmt = "%.#{@decimals}f"
        setup_spinbox_editing value, wrapping
      end

      # Removes the rounding error steps accumulate: a result that differs from its
      # displayed number by less than a millionth of the last shown digit becomes
      # that number. Ten steps of 0.1 then reach 1.0 rather than just short of it
      # (one more step would change the value but not the text), and stepping back
      # reaches 0.0 rather than a tiny negative shown as "-0.00". A step finer than
      # `#decimals` is left alone.
      protected def settle_step(v : Float64) : Float64
        shown = v.round(@decimals)
        noise = Math.min(10.0 ** -(@decimals + 6), @single_step.abs * 1e-3)
        # `+ 0.0` turns a negative zero into a plain one.
        (shown - v).abs < noise ? shown + 0.0 : v
      end

      # Emit the `Float64` value-change signal (`RangedValue` hook).
      protected def emit_value_change : Nil
        emit Crysterm::Event::DoubleValueChanged, @value
      end

      # `#emit_range_change` comes from `Mixin::RangedValue`, which routes a
      # `Float64` instantiation to `Event::DoubleRangeChanged`.

      # The value formatted to `#decimals` places.
      def formatted_value : String
        @fmt % @value
      end

      # The committed value as shown in the box (`Mixin::SpinBoxEditing` hook).
      protected def body_text : String
        formatted_value
      end

      # Parse the edit buffer to this widget's `Float64` (`Mixin::SpinBoxEditing`
      # hook); `nil` on failure.
      protected def parse_buffer(buf : String) : Float64?
        buf.to_f?
      end

      # Double spin box: also accepts a single decimal point as an entry char.
      protected def extra_entry_char?(ch : Char) : Bool
        ch == '.' && !@editing.to_s.includes?('.')
      end
    end
  end
end
