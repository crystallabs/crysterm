require "./abstract_interactive"
require "./abstract_item_view"
require "../mixin/item_view"
require "../mixin/popup"

module Crysterm
  class Widget
    # Drop-down selector, modeled after Qt's `QComboBox`.
    #
    # Closed, it shows the current value followed by a `▾` marker. Opening it
    # (Enter / Space / Down / click) drops a `List` popup below the box;
    # choosing an item closes the popup and updates the value. While closed,
    # Up/Down cycle the value in place.
    #
    # With `#editable?` the box also accepts free text: typing filters the popup
    # to the matching options (case-insensitive substring), Up/Down move the
    # highlight, and Enter commits the highlighted option — or the typed text
    # itself when nothing matches.
    #
    # Emits `Event::CurrentChanged` (the new `#current_index`) on any value
    # change — Qt's `currentIndexChanged` — and `Event::Activated` (the chosen text)
    # only when the *user* picks or cycles a value — Qt's `activated`.
    #
    # The collection is called `#options` (`items` is `Widget`'s child widgets),
    # but the per-item verbs are Qt's `QComboBox` ones:
    # `#add_item`/`#insert_item`/`#remove_item`/`#clear`/`#count`/`#item_text`.
    #
    # <!-- widget-examples:capture v1 -->
    # ![ComboBox screenshot](../../tests/widget/combo_box/combo_box.5s.apng)
    # <!-- /widget-examples:capture -->
    class ComboBox < AbstractInteractive
      # Pop-up lifecycle: open flag, modal grab, outside-click dismissal,
      # teardown. Requires `#popup_widget` and `#hide_popup`.
      include Mixin::Popup

      # A combo is fixed-size: it honors its given `width` rather than shrinking
      # to the `"value ▾"` content like an `Input` would — else its clickable
      # area collapses to a few cells.
      @shrink_to_fit = false

      # The drop-down list. A choice routes back to the owning combo instead of
      # emitting list item events.
      class Popup < AbstractItemView
        include Mixin::ItemView
        include ::Crysterm::Overlay::Floor

        # A single click on any row commits it.
        @activate_on_click = true

        # Moving the pointer onto a row highlights it, no click required (like a
        # desktop combo drop-down).
        @hover_select = true

        # The wheel scrolls the viewport under a stationary pointer, so it and
        # hover-select agree instead of fighting over the selection.
        @wheel_mode = Mixin::ItemView::WheelMode::ScrollViewUnderPointer

        # How many option rows the owning combo wants visible. The popup's outer
        # height is this plus its own border/padding (`#ivertical`).
        property visible_rows : Int32 = 1

        getter combo : ComboBox?
        protected setter combo

        def activate_current
          combo.try &.commit current_index
        end

        def cancel_current
          combo.try &.hide_popup
        end

        # Re-places against the combo's final geometry once the cascade has
        # resolved the border: re-fits height to `#visible_rows` plus
        # `#ivertical` and re-decides below-vs-above. Runs every render (not
        # only at open) to catch a themed border or relayout that moved the
        # combo. Falls back to a height-only refit if no owning combo.
        def paint(*, with_children = true)
          if c = combo
            c.place_popup self
          else
            h = @visible_rows + ivertical
            self.height = h unless height == h
          end
          super
        end
      end

      getter options : Array(String)

      @selected : Int32 = 0

      # Index of the current option (Qt's `QComboBox#currentIndex`). Assigning
      # clamps to the option list and routes through the same path a user's
      # choice takes, so `#current_text`, the edit buffer, the filtered popup and
      # the rendered content all follow and `Event::CurrentChanged` fires.
      def current_index : Int32
        @selected
      end

      # :ditto: — returns the clamped index that was actually selected (`@selected`
      # unchanged when there are no options), Crystal setter idiom, since the
      # value is already computed inside.
      def current_index=(index : Int) : Int32
        return @selected if @options.empty?
        i = index.clamp(0, @options.size - 1)
        set_value @options[i], i
        i
      end

      @value : String = ""

      # Tag-stripped text of the current selection (or the typed text, when
      # `#editable?` and it doesn't match an option). Qt's `QComboBox#currentText`.
      def current_text : String
        @value
      end

      # Selects the option whose text is *text* (Qt's `setCurrentText`). With no
      # such option, an `#editable?` box takes *text* as its free-text value —
      # exactly as if it had been typed and committed — and a non-editable one is
      # left alone, since it has no way to show a value that isn't an option.
      def current_text=(text : String) : String
        if i = @options.index text
          set_value text, i
        elsif editable?
          set_value text
        end
        current_text
      end

      # Whether the box accepts free-text entry that filters the options
      # (Qt's `QComboBox#editable`).
      property? editable : Bool = false

      # Maximum number of rows shown in the popup before it scrolls (Qt's
      # `QComboBox#maxVisibleItems`).
      property max_visible_items : Int32 = 6

      # Editable-mode text buffer.
      @text : String = ""
      # Options currently shown in the popup (the filtered subset in editable
      # mode; all of them otherwise).
      @filtered : Array(String) = [] of String

      # A case-folded (downcased) mirror of `@options`, indices aligned with it,
      # used by `#refilter`'s case-insensitive substring match. Memoized and
      # rebuilt lazily (on the next `#refilter`) rather than re-downcasing the
      # whole option list on every keystroke; invalidated (set to `nil`) at
      # every point `@options` is replaced or mutated — the `#options=` setter
      # and `#refresh_options` (the funnel every `#add_item`/`#add_items`/
      # `#insert_item`/`#remove_item`/`#clear` already calls).
      @options_lc : Array(String)?

      @popup : Popup?

      # True once the open popup has been anchored against the combo's *painted*
      # rect (i.e. the combo was actually rendered while open). Distinguishes
      # "just opened, not yet rendered" (anchor on layout coords, wait for the
      # next frame) from "was visible, now scrolled fully out of view" (dismiss).
      # Reset on each fresh open.
      @popup_anchored = false

      def initialize(options : Enumerable(String) = [] of String, current_index = 0, editable = false, **input)
        @options = options.to_a
        @editable = editable

        super **{keys: true}.merge(input)

        @selected = @options.empty? ? 0 : current_index.clamp(0, @options.size - 1)
        @value = @options[@selected]? || ""
        # Edit buffer starts empty; committed `@value` is shown until the user types.
        @text = ""
        @filtered = @options.dup

        handle Crysterm::Event::KeyPress
        on Crysterm::Event::Click, ->handle_click(Crysterm::Event::Click)

        # Mouse wheel cycles the value while closed; while open it scrolls the
        # drop-down, keeping the selection under the pointer, rather than
        # dragging the highlight like an arrow key.
        on(Crysterm::Event::Mouse) do |e|
          if e.action.wheel_down?
            @open ? @popup.try(&.wheel_scroll(1)) : cycle(1)
            e.accept
            update!
          elsif e.action.wheel_up?
            @open ? @popup.try(&.wheel_scroll(-1)) : cycle(-1)
            e.accept
            update!
          end
        end

        # An editable combo keeps focus while open, so nothing else would close
        # the popup if focus leaves via Tab. Focus moving *into* our own
        # drop-down must NOT dismiss it — the window implicitly focuses the
        # scrollable list under the pointer on a wheel, which would close the
        # popup mid-scroll. Only a blur outside combo+popup closes.
        on(Crysterm::Event::FocusOut) do |e|
          next unless editable? && @open
          nf = e.next_focused
          next if nf && (p = @popup) && (nf == p || nf.descendant_of?(p))
          # `refocus: false`: this runs mid-`_focus`, so refocusing would
          # re-enter the focus machinery, bounce focus back onto the combo (Tab
          # needed twice) and duplicate a focus-history entry.
          hide_popup refocus: false
        end

        update_content
      end

      # The drop-down list.
      def popup_widget : ::Crysterm::Widget?
        @popup
      end

      private def printable?(ch : Char) : Bool
        o = ch.ord
        o >= 32 && o != 127
      end

      # The arrow baked into the current content, so `#paint` can notice a
      # restyle and refresh.
      @_arrow : Char? = nil

      private def update_content
        # While editing, show the typed buffer; otherwise show the committed value.
        shown = editable? ? (@text.empty? ? @value : @text) : @value
        arrow = @_arrow = dropdown_arrow
        suffix = arrow ? " #{arrow}" : ""
        if shown.empty? && @options.empty? && !editable?
          set_content suffix
        else
          set_content "#{shown}#{suffix}"
        end
      end

      # Refreshes the content when the resolved arrow changed out from under it;
      # a no-op on the steady-state frame.
      def paint(*, with_children = true)
        update_content if @_arrow != dropdown_arrow
        super
      end

      # Recomputes the popup's option subset: a case-insensitive substring filter
      # on the typed text in editable mode, all options otherwise. The filter
      # matches against `@options_lc`, a memoized case-folded mirror rebuilt
      # here only when invalidated (`nil`), so a keystroke doesn't re-downcase
      # every option — filtering by index keeps the displayed strings the
      # originals rather than their downcased mirrors.
      private def refilter
        @filtered =
          if editable? && !@text.empty?
            q = @text.downcase
            lc = @options_lc ||= @options.map &.downcase
            result = [] of String
            lc.each_with_index do |s, i|
              result << @options[i] if s.includes?(q)
            end
            result
          else
            @options.dup
          end
      end

      # Replaces the list of choices, keeping the selection in range.
      def options=(opts : Enumerable(String))
        was = current_state
        @options = opts.to_a
        @options_lc = nil
        @selected = @selected.clamp(0, Math.max(0, @options.size - 1))
        @value = @options[@selected]? || ""
        refresh_options was
      end

      # Number of options (Qt's `QComboBox#count`).
      def count : Int32
        @options.size
      end

      # The text of the option at *index*, or `nil` when out of range (Qt's
      # `itemText`).
      def item_text(index : Int) : String?
        # Guard the negative index explicitly: Crystal's `[]?` counts a negative
        # from the end, so `item_text(-1)` would answer with the *last* option.
        return if index < 0
        @options[index]?
      end

      # Appends an option (Qt's `addItem`). Returns its index.
      def add_item(text : String) : Int32
        insert_item @options.size, text
      end

      # Bulk-appends *texts* (Qt's `addItems`), one `Event::CurrentChanged`
      # emission for the whole batch rather than one per item — same first-item
      # arrival logic as `#add_item`/`#insert_item`, applied to every element
      # before the single `#refresh_options` at the end.
      def add_items(texts : Enumerable(String)) : Nil
        arr = texts.to_a
        return if arr.empty?
        was = current_state
        first = @options.empty?
        @options.concat arr
        # Only a first arrival changes the value, as in `#insert_item`: an
        # editable box's free text stays when options are appended to it.
        if first
          @selected = 0
          @value = @options[0]
        end
        refresh_options was
      end

      # Inserts an option at *index* (clamped to the end), like Qt's
      # `insertItem`; returns the index it landed at. The current option stays
      # current, following its shift.
      def insert_item(index : Int, text : String) : Int32
        was = current_state
        i = index.clamp(0, @options.size)
        @options.insert i, text
        if @options.size == 1
          # First option to arrive: nothing was selectable before, so it becomes
          # the value.
          @selected = 0
          @value = text
        elsif i <= @selected
          # Inserted at or before the current option, which therefore shifted
          # right — follow it, rather than leave the index on its new neighbor.
          @selected += 1
        end
        refresh_options was
        i
      end

      # Removes the option at *index* (Qt's `removeItem`); out of range is a
      # no-op. Returns the removed text.
      def remove_item(index : Int) : String?
        return unless 0 <= index < @options.size
        was = current_state
        i = index.to_i
        # An editable box's free text (a value that is not the current option)
        # survives the removal of any other option.
        free_text = editable? && i != @selected && @options[@selected]? != @value
        text = @options.delete_at i
        # Removing *before* the current option shifts it left. Removing the
        # current one itself leaves the index on its successor (Qt's behavior),
        # and the clamp catches removing the last.
        @selected -= 1 if i < @selected
        @selected = @selected.clamp(0, Math.max(0, @options.size - 1))
        # An editable box may be showing free text that was never an option;
        # emptying the list must not silently blank it.
        @value = @options[@selected]? || (editable? ? @value : "") unless free_text
        refresh_options was
        text
      end

      # Drops every option (Qt's `clear`).
      def clear : Nil
        was = current_state
        @options.clear
        @selected = 0
        @value = ""
        refresh_options was
      end

      # Subscribes *block* to selection changes — the block spelling of
      # `on(Event::CurrentChanged) { |e| ... }` (Qt's `currentIndexChanged`),
      # mirroring `AbstractButton#on_clicked`; returns the `Subscription` so
      # the caller can disconnect. The block receives the new index.
      def on_current_index_changed(&block : Int32 ->) : ::EventHandler::Subscription
        on(::Crysterm::Event::CurrentChanged) { |e| block.call e.index }
      end

      # :ditto: — present-tense spelling, kept as an alias of the past-tense
      # canonical (sugar names mirror their event names).
      def on_current_index_change(&block : Int32 ->) : ::EventHandler::Subscription
        on_current_index_changed(&block)
      end

      # The `{index, value}` pair a list mutation might move, sampled before it
      # runs so `#refresh_options` can tell whether to report a change.
      private def current_state : Tuple(Int32, String)
        {@selected, @value}
      end

      # Shared tail of every option-list mutation: re-filters, re-fits an open
      # drop-down, refreshes the rendered value, and reports
      # `Event::CurrentChanged` if the mutation moved the selection off *was*.
      #
      # An open drop-down must be re-fitted to the new options, or a click on a
      # visible row resolves against the new `@filtered` and commits a value the
      # user never saw.
      private def refresh_options(was : Tuple(Int32, String)) : Nil
        # Keep edit buffer empty so the box shows the committed value.
        @text = ""
        # `@options` was just mutated (push/insert/delete_at/clear) by the
        # caller — the case-folded mirror `#refilter` uses is now stale.
        @options_lc = nil
        refilter
        refresh_popup
        update_content
        update!
        emit Crysterm::Event::CurrentChanged, @selected if was != current_state
      end

      # Drops the popup open (Qt's `showPopup`). In editable mode the combo keeps
      # focus (so typing keeps filtering); otherwise focus moves into the popup
      # for navigation.
      def show_popup
        return if @open
        return if !editable? && @options.empty?
        @popup_anchored = false
        pop = ensure_popup
        # An editable combo keeps keyboard focus and drives the popup
        # indirectly, so the popup must stay off the wheel-implicit-focus path:
        # else wheeling over the open list focuses the list, blurs the combo,
        # and dismisses the drop-down. A non-editable combo navigates the popup
        # directly, so it keeps it focusable.
        pop.focus_on_click = !editable?
        refilter
        pop.items = @filtered
        # Highlight lands on current selection; editable mode starts at top
        # since the popup is a freshly filtered list.
        pop.current_index = editable? ? 0 : @selected.clamp(0, Math.max(0, @filtered.size - 1))
        position_popup pop
        present_popup pop, focus_popup: !editable?
      end

      # Closes the popup (Qt's `hidePopup`) without changing the value, and
      # refocuses the combo. Pass `refocus: false` when closing because focus is
      # already moving elsewhere — refocusing mid-blur would re-enter the focus
      # machinery and bounce focus back onto the combo.
      def hide_popup(refocus : Bool = true)
        return unless teardown_popup
        # End editing session: drop filter buffer so the box shows committed value.
        if editable?
          @text = ""
          update_content
        end
        focus if refocus
      end

      # Commits the choice at *index* into the currently-shown (`@filtered`) list:
      # updates the value, closes the popup, and emits `Event::Activated` (Qt's
      # `activated`), which fires for the user's pick even when it re-picks the
      # value already current.
      def commit(index : Int)
        # An out-of-range row commits nothing, so it activates nothing either —
        # it only dismisses the drop-down.
        return hide_popup unless v = @filtered[index]?
        # Non-editable: `@filtered` is `@options` itself, so the index maps
        # directly — pass it through so a repeated option label commits the row
        # actually picked. Editable: the popup is a filtered subset whose index
        # doesn't map to `@options`; fall back to value lookup.
        set_value v, editable? ? nil : index.to_i
        hide_popup
        emit Crysterm::Event::Activated, @value
      end

      # Commits the free-text buffer (editable mode, no matching option).
      protected def commit_text
        set_value @text
        hide_popup
        emit Crysterm::Event::Activated, @value
      end

      # Sets the displayed value, recording which option index it corresponds to,
      # and emits `Event::CurrentChanged` when either actually moved. When the
      # caller knows the authoritative index (cycling, or a click on a specific
      # row), pass it as *index*; otherwise it is looked up by value, which with
      # duplicate labels resolves to the first match.
      #
      # Every write to `@value`/`@selected` goes through here, so nothing can
      # leave the two — or the rendered content — out of step.
      private def set_value(v : String, index : Int32? = nil)
        i = index || @options.index(v) || @selected
        changed = @value != v || @selected != i
        @value = v
        # Clear edit buffer so display reverts to the committed value.
        @text = ""
        @selected = i
        update_content
        emit Crysterm::Event::CurrentChanged, @selected if changed
      end

      # Restores the initial state: selects the first option (empty when there
      # are none) and clears any typed edit buffer. Programmatic, so it reports
      # `Event::CurrentChanged` but not the user-activation `Event::Activated`.
      def reset
        set_value @options.first? || "", 0
        update!
      end

      # Cycles the selection by *delta* without opening the popup (Qt changes the
      # current item with the arrow keys on a closed, non-editable combo, and
      # counts that as an activation).
      def cycle(delta : Int)
        return if @options.empty?
        n = @options.size
        # Crystal's `%` with a positive divisor is always non-negative, so this
        # wraps a negative delta correctly with no extra guard.
        i = (@selected + delta) % n
        # Pass the index as authoritative: value-based lookup would resolve a
        # repeated label to its first occurrence, preventing cycling onto a
        # later duplicate.
        set_value @options[i], i
        emit Crysterm::Event::Activated, @value
        update!
      end

      private def ensure_popup : Popup
        # A cross-window reparent strands the cached popup on the old window
        # (it is a *window* child, not ours): reopening would render the list
        # over there while placement and the dismiss grab use the new window.
        # Drop the stale popup and rebuild on the current window.
        @popup = refresh_satellite(@popup)
        @popup ||= begin
          pop = Popup.new(
            window: window,
            top: 0, left: 0,
            width: 12, height: 3,
          )
          pop.add_css_class "popup" # themed via `.popup { border: solid; ... }`
          pop.combo = self
          # A non-editable combo focuses the popup; when focus then leaves the
          # combo+popup pair (e.g. Tab out of the open list), nothing else would
          # dismiss it, leaving it open with a live modal grab until an outside
          # click. `refocus: false`: focus is already moving on.
          pop.on(Crysterm::Event::FocusOut) do |e|
            next unless @open
            nf = e.next_focused
            next if nf && (nf == self || nf == pop || nf.descendant_of?(pop) || nf.descendant_of?(self))
            hide_popup refocus: false
          end
          window.append pop
          pop.hide
          pop
        end
      end

      # Refreshes the open popup's rows after the filter or the options change,
      # re-fitting its height to the new match count. An editable combo's
      # highlight goes to the top of the freshly filtered list; a non-editable
      # one keeps the highlighted option (`Mixin::ItemView#items=`), which Enter
      # commits.
      private def refresh_popup
        if @open && (pop = @popup)
          pop.items = @filtered
          pop.current_index = 0 if editable?
          position_popup pop
        end
      end

      private def position_popup(pop : Popup)
        rows = Math.min(Math.max(@filtered.size, 1), @max_visible_items)
        pop.visible_rows = rows
        place_popup pop
      end

      # Places the drop-down against the combo: below when its full height fits,
      # otherwise flipped above (Qt opens upward when the list would run off the
      # bottom), clamped on-window.
      #
      # Outer height = visible rows plus the popup's own border/padding
      # (`#ivertical`), so themed borders size correctly; width tracks the combo.
      # `Overlay.place_child` owns the below/above fit choice, the on-window
      # clamp, and the single absolute→window-local inset conversion (a
      # window-appended popup's `left`/`top` are relative to the window content
      # origin). Guarded assignments make it a steady-state no-op.
      def place_popup(pop : Popup) : Nil
        want = pop.visible_rows + pop.ivertical
        pop.height = want unless pop.height == want
        w = Math.max(awidth, 4)
        pop.width = w unless pop.width == w
        # Anchor on the combo's *painted* rect, not its layout coords: inside a
        # scrolled/child_base ancestor the two diverge by the ancestor's scroll
        # base, and the popup (a window child) is painted exactly where we put
        # it — so layout coords would open the list detached from the visible
        # combo. Mirrors Menu#open_submenu (also anchored on the painted rect).
        if last_rendered_position?
          @popup_anchored = true
        elsif @popup_anchored
          # Was anchored on a painted rect before, but the combo has no painted
          # rect this frame — it scrolled fully out of view. Re-anchoring on
          # layout coords would drop the list somewhere unrelated, so dismiss it.
          hide_popup
          return
        else
          # Not yet rendered while open — anchor on layout coords; the next
          # frame re-runs with the real painted rect. (`last_rendered_position?`
          # is nil in this arm, so `painted_rect` yields the layout fallback.)
        end
        # One placement for both the painted-rect and the layout-fallback arm:
        # `painted_rect` deliberately yields the right anchor in either case.
        # It re-calls `last_rendered_position?` — redundant but cheap (it's
        # memoized: `return pos if pos.aleft`), so don't "optimize" it back into
        # a hand-spelled `{lp.xi, lp.yi, …}` tuple literal or hoist it into a
        # local.
        Overlay.place_child(pop, painted_rect, {w, want}, Overlay::BELOW_ABOVE)
      rescue
        # Not laid out yet — keep defaults; render re-runs with real geometry.
      end

      # The combo drives Up/Down/Enter itself (cycling the closed value or
      # navigating the open popup) and its own one-row viewport never scrolls,
      # so the `Mixin::Interactive` viewport-scroll handler must stand down.
      # Otherwise it consumes Up/Down/PageUp/... as scroll keys even when the
      # combo took no action (e.g. an empty non-editable combo), starving
      # ancestors like a Dialog's Up/Enter accelerator. Mirrors
      # `Mixin::TextEditing#viewer_scroll_keys?`, which stands down while it owns
      # those keys.
      def viewer_scroll_keys? : Bool
        false
      end

      def handle_key_press(e)
        return handle_key_press_editable(e) if editable?

        return if @open
        if e.key == Tput::Key::Down || e.key == Tput::Key::Enter || e.char == ' '
          show_popup
          # Accept only when the popup actually opened (`show_popup` no-ops on
          # an empty non-editable combo): consuming a no-op Enter would starve
          # an enclosing Dialog's Enter-accept accelerator.
          e.accept if @open
        elsif e.key == Tput::Key::Up
          # `cycle` no-ops on empty options — same accept-only-when-acted-on
          # gate, so the key stays available to ancestors.
          unless @options.empty?
            cycle -1
            e.accept
          end
        end
      end

      # Opens the popup if closed, steps its highlight (block yields the live
      # popup so the caller picks `#down`/`#up`), then accepts *e* and repaints.
      private def step_open_popup(e, &)
        show_popup unless @open
        @popup.try { |p| yield p }
        e.accept
        update!
      end

      # Key handling for an editable combo: the box keeps focus and drives the
      # (filtering) popup itself.
      private def handle_key_press_editable(e)
        k = e.key
        ch = e.char

        if k == Tput::Key::Enter
          if @open
            @filtered.empty? ? commit_text : commit(@popup.try(&.current_index) || 0)
          else
            show_popup
          end
          e.accept
        elsif k == Tput::Key::Escape
          # Consume Escape only when it actually dismisses the popup — with it
          # closed the key must bubble (Qt: QComboBox ignores Escape when the
          # popup is closed), or an enclosing Dialog can never Escape-reject.
          # Mirrors Mixin::SpinBoxEditing's `editing?` gate and DateEdit's
          # `@open` gate.
          if @open
            hide_popup
            e.accept
          end
        elsif k == Tput::Key::Down
          step_open_popup(e, &.down)
        elsif k == Tput::Key::Up
          step_open_popup(e, &.up)
        elsif k == Tput::Key::Backspace || k == Tput::Key::CtrlH
          # Accept only when a character was actually erased: Backspace on an
          # empty filter buffer is a no-op and must stay available to ancestors.
          unless @text.empty?
            @text = @text[0...-1]
            refilter
            refresh_popup
            update_content
            update!
            e.accept
          end
        elsif ch && !k && printable?(ch)
          @text += ch
          refilter
          show_popup unless @open
          refresh_popup
          update_content
          update!
          e.accept
        end
      end

      # (`handle_*`, not `on_*` — see `AbstractButton#handle_click`.)
      def handle_click(e)
        toggle_popup
      end

      # The popup is a window child (to overlay outside the combo's own box), so
      # it isn't torn down with the combo automatically.
      def destroy
        teardown_popup_on_destroy
        @popup = nil
        super
      end
    end
  end
end
