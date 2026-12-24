require "./box"
require "../layout/hbox"
require "./line_prompt"

module Crysterm
  class Widget
    # Horizontal status bar, modeled after Qt's `QStatusBar`.
    #
    # Shows a temporary `#message` on the left (set with `#show_message`,
    # optionally auto-clearing after a timeout) and any number of *permanent*
    # sections right-aligned (added with `#add_permanent`). Typically one row tall
    # at the bottom of a window.
    #
    # ```
    # bar = Widget::StatusBar.new parent: window, bottom: 0, left: 0, width: "100%", height: 1
    # bar.add_permanent "UTF-8"
    # bar.add_permanent "Ln 1, Col 1"
    # bar.show_message "Saved", 2.seconds
    # ```
    #
    # A bar can also be built from *widgets* — Qt's `addPermanentWidget`,
    # here `#add_permanent_widget` — for fields that do more than show text:
    # a live `Label`, a `ToolButton` that toggles a mode on click. The bar's
    # layout is a `Layout::HBox` packed against the right edge, so the fields
    # sit in one row in add order at the bar's right, as a `QStatusBar`'s
    # permanent widgets do, each as wide as its `width` spec (a percentage
    # divides the bar proportionally at any terminal width) and those without
    # one sharing the rest. The painted message and text sections keep to the
    # cells left of the first field.
    #
    # Every change of the message — shown, replaced, cleared by hand or by
    # its timeout — is reported through `Event::MessageChanged` (Qt's
    # `messageChanged`), carrying the new text or `""`.
    #
    # A field that may give way to the message is added with `#add_widget`
    # (Qt's `addWidget`): such *normal* fields sit left of the permanent
    # ones whatever the add order, and are hidden while a temporary message
    # shows, which takes their room — so a bar whose fields fill it (a
    # document name taking the rest of the width) can still flash "Saved".
    # Fields size themselves by their `width` specs here, where Qt's take a
    # stretch factor.
    #
    # The bar can also ask a question in place of itself, the way vi's
    # command line replaces the status line: `#prompt` shows a `LinePrompt`
    # over the whole bar until the user answers (Enter) or gives up (Escape,
    # or Backspace on an empty line), then the fields return.
    #
    # ```
    # bar.prompt("Save as: ", "notes.md") { |path| save path if path }
    # ```
    #
    # ```
    # name = Widget::Label.new content: "notes.md" # takes the rest
    # pos = Widget::Label.new width: "15%", content: "Ln 1, Col 1"
    # ovr = Widget::ToolButton.new width: 5, text: "INS"
    # ovr.on_clicked { editor.overwrite_mode = !editor.overwrite_mode? }
    # bar.add_widget name # gives way to a message
    # bar.add_permanent_widget pos
    # bar.add_permanent_widget ovr
    # bar.show_message "Saved notes.md", 3.seconds
    # ```
    # Excluded from the DOM-loader registry: self-populating composite
    # (see `Crysterm::DOM::Skip`).
    @[::Crysterm::DOM::Skip]
    # <!-- widget-examples:capture v1 -->
    # ![StatusBar screenshot](../../tests/widget/status_bar/status_bar.5s.apng)
    # <!-- /widget-examples:capture -->
    class StatusBar < Box
      # Generation-guarded timed dismissal: a pending `#show_message` timeout only
      # clears *its own* message, not a newer one.
      include ::Crysterm::Mixin::TimedDismissal

      # The current temporary (left-aligned) message.
      getter message : String = ""

      # Permanent (right-aligned) sections, in insertion order; the first added
      # sits left-most of the right group (Qt's `addPermanentWidget` order).
      @permanent = [] of String

      # A snapshot of the permanent sections' texts. A copy, not the live array:
      # the render string is cached against the sections, so mutating them
      # behind the bar's back would paint stale text. Add and remove through
      # `#add_permanent`/`#clear_permanent`, and rewrite one through its
      # `Section` handle — all of which keep the cache honest.
      def permanent : Array(String)
        @permanent.dup
      end

      # Cached joined render string for `#permanent`, rebuilt only when the
      # sections change.
      @permanent_text = ""

      # Cached left-truncated permanent string plus the `(avail, source)` it was
      # built for, so a steady-state overflowing status bar doesn't slice a fresh
      # substring every frame.
      @_trunc : String = ""
      @_trunc_key : Tuple(Int32, String)?

      # `style_to_attr` memo for the per-frame permanent-section overlay: the
      # bar redraws every render with an unchanged style, so the attr
      # derivation is skipped until a style setter (or a cascade swap)
      # invalidates it.
      @attr_memo = Style::AttrMemo.new

      def initialize(**box)
        super **box
        # Keyboard-reachable chrome, like `MenuBar`/`ToolBar` — but the bar
        # itself takes no keys, so the F6/Shift+F6 region cycle (see
        # `window_region_focus.cr`) only actually stops here once the bar hosts
        # a focusable child widget. Turn off via `region_focusable = false`.
        @region_focusable = true
        # Fields (`#add_permanent_widget`) form one row at the right, the
        # message to their left (`QStatusBar`); an app that wants another
        # arrangement assigns its own engine.
        self.layout = Layout::HBox.new justify: Layout::Box::Justify::End
      end

      # Adds *widget* as a field of the bar (Qt's `addPermanentWidget`):
      # parented here and placed by the bar's layout after the fields added
      # before it. Adding the same widget twice is a no-op. Returns *widget*.
      def add_permanent_widget(widget : Widget) : Widget
        return widget if @permanent_widgets.includes? widget
        # A normal field turns permanent, shown again if a message hid it.
        remove_widget widget
        # Appended before it is registered: appending a widget that is already
        # a child here detaches it first (`#remove`), which unregisters it.
        append widget
        @permanent_widgets << widget
        # A full-width message covering the fields covers a new one too.
        if @covering && widget.visible?
          widget.hide
          @covered << widget
        end
        update!
        widget
      end

      # Removes *widget* from the bar, detaching (not destroying) it (Qt's
      # `removeWidget`); a no-op when it is not a field here.
      def remove_permanent_widget(widget : Widget) : Nil
        return unless @permanent_widgets.delete widget
        widget.show if @covered.delete widget
        remove widget
        update!
      end

      # The permanent fields, in add order. A copy — add and remove through
      # `#add_permanent_widget`/`#remove_permanent_widget`, which also do the
      # parenting.
      def permanent_widgets : Array(Widget)
        @permanent_widgets.dup
      end

      @permanent_widgets = [] of Widget

      # Adds *widget* as a normal field of the bar (Qt's `addWidget`): placed
      # after the normal fields added before it and before every permanent
      # one, and hidden while a temporary message shows (`#show_message`),
      # which paints in its place — a permanent field keeps its cells. Adding
      # the same widget twice is a no-op. Returns *widget*.
      #
      # Only a field the bar hid comes back when the message clears
      # (`QStatusBar::hideOrShow`): one the application hid itself stays
      # hidden until the application shows it.
      def add_widget(widget : Widget) : Widget
        return widget if @normal_widgets.includes? widget
        # A permanent field turns normal, shown again if a message covered it.
        remove_permanent_widget widget
        # Parented before it is registered, as in `#add_permanent_widget`;
        # detached first so the index below is not shifted by its own removal.
        widget.remove_from_parent
        if (first = @permanent_widgets.first?) && (index = @children.index(first))
          insert widget, index
        else
          append widget
        end
        @normal_widgets << widget
        displace widget if message_showing?
        update!
        widget
      end

      # Removes a normal field, detaching (not destroying) it (Qt's
      # `removeWidget`); a no-op when it is not one here. A field the bar
      # hid for a message is shown again first, so it leaves in the state
      # the application last gave it. (Qt hides a removed widget instead,
      # because there it stays a child of the bar; here it is detached.)
      def remove_widget(widget : Widget) : Nil
        return unless @normal_widgets.delete widget
        widget.show if @displaced.delete widget
        remove widget
        update!
      end

      # The normal fields, in add order. A copy — add and remove through
      # `#add_widget`/`#remove_widget`.
      def normal_widgets : Array(Widget)
        @normal_widgets.dup
      end

      @normal_widgets = [] of Widget

      # Every detach unregisters the field, whatever the path — the
      # `#remove_*_widget` pair, a generic `#remove`, or `Widget#destroy`
      # (which lands here through `parent.remove`) — so a field destroyed
      # behind the bar's back neither stops the painted sections at the
      # column it last had nor is shown again when a message clears.
      def remove(element)
        super
        @normal_widgets.delete element
        @permanent_widgets.delete element
        @displaced.delete element
        @covered.delete element
      end

      # The normal fields the bar hid for the current message — the ones to
      # show again when it clears. A field hidden by the application before
      # the message is not among them and stays hidden.
      @displaced = [] of Widget

      # Whether a temporary message is up, displacing the normal fields.
      private def message_showing? : Bool
        !@message.empty?
      end

      # Whether the message showing was put up with `full_width: true`
      # (`#show_message`): it may then cover the permanent fields and
      # sections too, when it does not fit beside them.
      getter? full_width_message : Bool = false

      # Whether the full-width message is covering the permanent fields and
      # sections this moment — they are hidden (`@covered`) and unpainted.
      @covering = false

      # The permanent fields the bar hid for a full-width message, to show
      # again when it goes; one the application hid itself is not among
      # them, as with `@displaced`.
      @covered = [] of Widget

      # The cells a message had left of the permanent fields and sections
      # in the last frame painted without covering them, or `nil` before
      # the first: what decides whether a full-width message fits beside
      # them or covers them. While they are covered, a change of the bar's
      # width moves it by as much (see `#measure_message_room`).
      @message_room : Int32?

      # The bar's interior width `@message_room` was last measured or
      # moved for.
      @message_room_width = 0

      # Whether the correction of `@covering` a frame found wanting is
      # already posted (see `#paint`), so later frames do not post it again.
      @cover_pending = false

      # Whether *text*, as a full-width message, must cover the permanent
      # fields: it is wider than the room beside them. Unknown room (no
      # frame yet) counts as fitting; the first frame corrects it.
      private def needs_cover?(text : String) : Bool
        return false unless @full_width_message && !text.empty?
        return false if @permanent_widgets.empty? && @permanent.empty?
        room = @message_room || return false
        str_width(text) > room
      end

      # Covers the permanent fields and sections for a full-width message
      # that needs their cells, or brings them back when it no longer does
      # (cleared, replaced by an ordinary message, or by one that fits).
      private def apply_cover : Nil
        if needs_cover?(@message)
          return if @covering
          @covering = true
          @permanent_widgets.each do |w|
            next unless w.visible?
            w.hide
            @covered << w
          end
        else
          return unless @covering
          @covering = false
          @covered.each &.show
          @covered.clear
        end
      end

      # Measures `@message_room` from the frame just laid out: the cells
      # from the bar's left edge to a cell short of the left-most permanent
      # field or section. Only while no question is open. Reads the geometry
      # the paint left (`#lpos`), not `#with_inner_coords`, which would
      # render the bar again over the sections.
      #
      # Covered fields have no place to measure, so while they are covered
      # a resize moves the room by the change of the bar's width. That is
      # exact for fields of fixed width and too much for growing ones when
      # the bar widens — never too little, so a message that may fit now
      # uncovers them, and the frame after measures again for real (and
      # covers them again if it was wrong).
      private def measure_message_room : Nil
        return if prompting?
        return unless own = lpos
        xi = own.xi + ileft
        xl = own.xl - iright
        if @covering
          if room = @message_room
            @message_room = room + (xl - xi) - @message_room_width
          end
          @message_room_width = xl - xi
          return
        end
        @message_room_width = xl - xi
        edge = leftmost_field_x @permanent_widgets
        start = edge
        start = (edge ? edge - 1 : xl) - str_width(@permanent_text) unless @permanent.empty?
        @message_room = Math.max(0, start ? start - 1 - xi : xl - xi)
      end

      # Hides the visible normal fields while a message shows, and brings
      # back the ones it hid when the message clears; the message paints
      # across the cells they free.
      private def apply_message_to_fields : Nil
        if message_showing?
          @normal_widgets.each { |w| displace w }
        else
          @displaced.each &.show
          @displaced.clear
        end
      end

      # Hides *widget* for the message, remembering to show it again, unless
      # it is hidden already (by the application, or by this message).
      private def displace(widget : Widget) : Nil
        return unless widget.visible?
        widget.hide
        @displaced << widget
      end

      # The bar's prompt line, built on first use: a row of chrome over the
      # whole bar (not a field), hidden until `#prompt`.
      getter line_prompt : LinePrompt do
        pl = LinePrompt.new left: 0, top: 0, width: "100%", height: 1
        pl.layout_chrome = true
        append pl
        pl
      end

      # Asks *label* in place of the bar (see `LinePrompt#prompt`): the
      # fields and sections stand down until the answer — the entered text,
      # or `nil` when cancelled — is delivered to *callback*. The question
      # is asked in the bar's row, so a hidden bar asks it unseen (the field
      # still takes the keyboard): a host that hides its bars shows this one
      # for the question.
      def prompt(label : String, value : String = "", *, completer : Proc(String, Array(String))? = line_prompt.completer, &callback : String? ->) : Nil
        line_prompt.prompt(label, value, completer: completer, &callback)
      end

      # Whether a question is open in place of the bar.
      def prompting? : Bool
        @line_prompt.try(&.active?) || false
      end

      # The first interior column a visible field occupies this frame, in
      # absolute cells, or `nil` without fields — where the painted message
      # and text sections must stop. Read after the children rendered.
      private def fields_left : Int32?
        a = leftmost_field_x @normal_widgets
        b = leftmost_field_x @permanent_widgets
        a && b ? Math.min(a, b) : a || b
      end

      # The smallest `lpos.xi` among the visible *widgets* rendered this
      # frame, or `nil` when there is none.
      private def leftmost_field_x(widgets : Enumerable(Widget)) : Int32?
        left = nil.as(Int32?)
        widgets.each do |w|
          next unless w.visible?
          next unless pos = w.lpos
          left = pos.xi if left.nil? || pos.xi < left
        end
        left
      end

      # Shows *text* as the temporary message. With *timeout*, the message clears
      # itself after that span (unless replaced first); without, it stays until
      # the next `#show_message`/`#clear_message`. The normal fields
      # (`#add_widget`) stand down while the message shows.
      #
      # With *full_width*, the message may take the permanent fields' cells
      # as well (Qt has no such mode: there a message only ever displaces
      # the normal widgets): when it fits beside them they stay, and when
      # it does not they and the text sections are hidden while it shows,
      # so it gets the whole bar — for a status tip, which is up only while
      # its entry is highlighted. Everything comes back when the message
      # clears or an ordinary message replaces it. Whether it fits is
      # judged against the bar as last painted.
      def show_message(text : String, timeout : Time::Span? = nil, *, full_width : Bool = false) : Nil
        # The timer is (re)armed either way; the same text again is otherwise
        # no change (`QStatusBar::showMessage`): no repaint, no event.
        gen = bump_dismiss_gen
        if timeout
          after timeout do
            # Marshal back onto the render fiber; only clear if still current.
            window?.try &.post do
              message_changed "" if dismiss_current?(gen)
            end
          end
        end
        message_changed text, full_width
      end

      # Clears the temporary message immediately (Qt's `clearMessage`); a
      # no-op when none is showing.
      def clear_message : Nil
        return unless message_showing?
        bump_dismiss_gen
        message_changed ""
      end

      # A pending timeout is disarmed with the bar (the mixin's teardown
      # bump): fired after, it would take down and report a message on a
      # widget that is gone, and until then its fiber would sleep toward it.
      def destroy
        bump_dismiss_gen
        super
      end

      # Puts *text* up as the message (or takes it down, with `""`): displaces
      # or restores the normal fields, repaints and reports the change
      # (`Event::MessageChanged`). Nothing happens for an unchanged text,
      # beyond taking on *full_width* (`#show_message`).
      private def message_changed(text : String, full_width : Bool = false) : Nil
        full_width &&= !text.empty?
        if @message == text
          return if @full_width_message == full_width
          @full_width_message = full_width
          apply_cover
          update!
          return
        end
        @message = text
        @full_width_message = full_width
        apply_message_to_fields
        apply_cover
        update!
        emit Crysterm::Event::MessageChanged, text
      end

      # :ditto: assignment form.
      def message=(text : String) : String
        show_message text
        text
      end

      # One permanent (right-aligned) section of a `StatusBar` — the handle
      # `#add_permanent` returns, through which the section's text is read and
      # rewritten in place:
      #
      # ```
      # pos = bar.add_permanent "Ln 1, Col 1"
      # pos.text = "Ln 4, Col 12"
      # ```
      #
      # A handle is a *view*: it holds a position, not a copy, so it goes stale if
      # sections are removed around it — take a fresh one from
      # `#permanent_sections`.
      struct Section
        # The owning bar and this section's position in it.
        getter owner : StatusBar
        getter index : Int32

        def initialize(@owner, @index)
        end

        # This section's text.
        def text : String
          @owner.permanent_at(@index) || ""
        end

        # Replaces this section's text — the idiom for live sections like a
        # `Ln, Col` readout. A no-op when the text is unchanged (or the handle
        # is stale).
        def text=(value : String) : String
          @owner.rewrite_permanent @index, value
          value
        end
      end

      # Appends a permanent right-aligned section (Qt's `addPermanentWidget`,
      # specialized to a text label) and returns its `Section` handle, through
      # which it can be updated in place.
      def add_permanent(text : String) : Section
        @permanent << text
        rebuild_permanent
        Section.new self, @permanent.size - 1
      end

      # Handles for every permanent section, in order — the item-object face of
      # the bar (`bar.permanent_sections[0].text = "…"`).
      def permanent_sections : Array(Section)
        Array(Section).new(@permanent.size) { |i| Section.new(self, i) }
      end

      # The live text at *index*, for `Section#text`.
      protected def permanent_at(index : Int32) : String?
        return unless index >= 0
        @permanent[index]?
      end

      # Rewrites the section at *index*; out of range (or unchanged) is a no-op.
      # Reached through `Section#text=`, which is the public spelling.
      protected def rewrite_permanent(index : Int32, text : String) : Nil
        return unless 0 <= index < @permanent.size
        return if @permanent[index] == text
        @permanent[index] = text
        rebuild_permanent
      end

      # Removes the first permanent section equal to *text* (Qt's
      # `removeWidget`, specialized to a text label); a no-op when none matches.
      def remove_permanent(text : String) : Nil
        idx = @permanent.index text
        return unless idx
        @permanent.delete_at idx
        rebuild_permanent
      end

      # Removes all permanent sections.
      def clear_permanent : Nil
        @permanent.clear
        rebuild_permanent
      end

      # Rebuilds the cached joined render string after any section change.
      private def rebuild_permanent : Nil
        @permanent_text = @permanent.join " #{glyph(Glyphs::Role::LineVertical)} "
        update!
      end

      def paint(*, with_children = true)
        # While a question is open the prompt line covers the bar: neither
        # the message nor the sections are painted under it.
        set_content(prompting? ? "" : @message)
        super
        draw_permanent unless prompting? || @covering
        measure_message_room
        correct_cover
      end

      # Posts a re-decision of the full-width cover when the frame just
      # painted disagrees with it — the room was unknown or has changed
      # (a resize, a field that grew when the normal ones stood down) —
      # since the fields cannot be hidden or shown in the middle of the
      # paint that laid them out.
      private def correct_cover : Nil
        return if @cover_pending
        return if needs_cover?(@message) == @covering
        return unless win = window?
        @cover_pending = true
        win.post do
          @cover_pending = false
          apply_cover
          update!
        end
      end

      # Overlays the permanent sections, right-aligned, after the base render
      # paints the background and (left) message. Uses freshly resolved
      # interior coordinates, so it never lags a frame behind a resize.
      private def draw_permanent : Nil
        return if @permanent.empty?
        with_inner_coords do |xi, xl, yi, _yl|
          # The fields own their cells; the sections end a cell short of them.
          fields_left.try { |fl| xl = Math.min(xl, fl - 1) }
          avail = xl - xi
          return if avail <= 0
          text = @permanent_text
          # Right-aligned: on overflow drop the *left* end so the tail (the most
          # recently added sections) stays visible. The sliced tail is cached
          # against `(avail, source)` so an overflowing bar doesn't re-slice each
          # frame. All accounting is in display cells (`str_width`), not
          # codepoints, or wide (CJK/emoji) sections misplace the run.
          tw = str_width text
          if tw > avail
            key = {avail, text}
            if @_trunc_key != key
              @_trunc_key = key
              # `tail_within` (the toolkit-wide helper): longest suffix fitting
              # `avail` cells, never splitting a grapheme.
              @_trunc = tail_within text, avail
            end
            text = @_trunc
            tw = str_width text
          end
          draw_text_run yi, xl - tw, text, xl, @attr_memo.fetch(style)
        end
      end
    end
  end
end
