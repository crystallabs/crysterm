require "../record_list"

module Crysterm
  class Widget
    module Pine
      # The Pine/Alpine SETUP / CONFIGURATION window: a scrollable list of
      # on/off configuration features, each drawn with a checkbox-style prefix:
      #
      # ```
      # [ ]  enable-incoming-folders     Show the incoming-folders collection
      # [X]  enable-aggregate-commands   Allow operating on several messages
      # ```
      #
      # Navigate with the arrow keys; toggle the selected feature with Enter or
      # the space bar. The selected row is drawn reverse.

      # A single configurable feature.
      class SetupOption
        # Internal feature name (Pine-style, e.g. `"enable-incoming-folders"`).
        property name : String

        # Short explanation shown to the right.
        property description : String

        # Whether the feature is currently on.
        property? enabled : Bool

        # Optional callback invoked whenever the value is toggled.
        property callback : Proc(Bool, Nil)?

        # Block form of `#callback=`; the block's value is discarded, so the
        # body needs no trailing `nil`.
        def callback(&block : Bool ->) : Nil
          @callback = block
        end

        def initialize(@name, @description = "", *, @enabled = false, @callback = nil)
        end

        # Block form: `Option.new(name, description, enabled: ...) { |on| ... }`.
        def initialize(name, description = "", *, enabled = false, &callback : Bool ->)
          initialize(name, description, enabled: enabled, callback: callback)
        end
      end

      # <!-- widget-examples:capture v1 -->
      # ![Setup screenshot](../../../tests/widget/pine/setup/setup.5s.apng)
      # <!-- /widget-examples:capture -->
      class Setup < RecordList(SetupOption)
        # Nested-name alias for the record type.
        alias Option = ::Crysterm::Widget::Pine::SetupOption

        def initialize(
          options : Array(Option) = [] of Option,
          **list,
        )
          super options, **list
        end

        record_accessors options, option, Option

        # Enter (via `Event::ItemActivated`) toggles the selected option rather than
        # running a one-shot callback.
        def activate
          toggle_selected
        end

        # Space always toggles the selected option.
        protected def space_toggles? : Bool
          true
        end

        # Toggles the currently-selected option and refreshes its row.
        def toggle_selected
          o = records[current_index]?
          return unless o
          o.enabled = !o.enabled?
          set_item current_index, format_row(o, current_index)
          o.callback.try &.call(o.enabled?)
          update!
        end

        # Formats one option into a `[X]`/`[ ]`-prefixed row.
        def format_row(item : Option, index : Int32) : String
          mark = item.enabled? ? "X" : " "
          "  [#{mark}]  #{Crysterm::Formatting.ljust(item.name, 32, full_unicode?)}#{item.description}"
        end
      end
    end
  end
end
