require "./text_editing/buffer"
require "./text_editing/flat_buffer"
require "./text_editing/document_buffer"

module Crysterm
  module Mixin
    # The "editable text buffer" concern: buffer, caret, wrapping, selection and
    # key handling, shared without inheritance.
    #
    # Qt's `QLineEdit` is a `QWidget`, *not* a `QAbstractScrollArea` (which is
    # `QPlainTextEdit`'s base). Crysterm mirrors that by sharing the editing
    # behavior as a module, so a widget can get it without becoming a scroll area.
    # The viewport machinery this calls (`@child_base`, `wrapped_lines`,
    # `ensure_visible`, `scroll`, `process_content`, …) lives on the base
    # `Widget`, so a plain `Box`/`Input` includer has it available.
    #
    # The including widget:
    #   * also includes a `Buffer` adapter — `FlatBuffer` (one `String`) or a
    #     `TextDocument`-backed one — supplying the `buf_*` methods and the
    #     `value`/`value=` widget API this module's shared logic calls;
    #   * calls `setup_text_editing` from `initialize` (after `super`) to wire the
    #     cursor-tracking and read handlers.
    module TextEditing
      include Buffer

      macro included
        @_reading = false
        @input_on_focus = false
        @_skip_rewind = false
      end

      # Whether finishing a read (Enter/Escape, or blur) should `rewind_focus`
      # back to the previously-focused widget. True suits one-shot inputs (a
      # prompt returning focus to its opener). A persistent form field that
      # wants to control focus itself (e.g. advance to the next field) sets
      # this false so finishing leaves focus put.
      property? rewind_on_done : Bool = true

      # Whether `Escape` ends the read session, cancelling it (`Event::Cancelled`,
      # the focus rewound as `#rewind_on_done?` says). True for a one-shot
      # field (`LineEdit`: a prompt given up), where it is the session model's
      # cancel. A multi-line editor or viewer (`TextEdit`, `PlainTextEdit`)
      # sets it false: as Qt's `QTextEdit` ignores the key, `Escape` is then
      # not consumed and goes on to the window — a dialog's reject, an
      # application's own key — and the pane keeps the focus, where ending the
      # session would have rewound it to whatever was focused before, or to
      # nothing.
      property? escape_cancels : Bool = true

      # Greyed-out prompt shown while the buffer is empty, like Qt's
      # `QLineEdit#placeholderText` / `QPlainTextEdit#placeholderText`. It is
      # purely visual: `#value` stays empty. Honored by every text widget
      # (`LineEdit`, `PlainTextEdit`, `TextEdit`), which is why it lives here
      # rather than on the single-line field.
      property placeholder_text : String = ""

      # Whether the placeholder — not the (empty) buffer — is what should be
      # drawn right now.
      def placeholder_visible? : Bool
        !@placeholder_text.empty? && value.empty?
      end

      # The buffer's text — Qt's `QLineEdit#text` / `QPlainTextEdit#toPlainText`,
      # and the name to reach for on a text widget.
      #
      # A synonym for `#value`, which stays the *generic* widget-value name every
      # value widget answers to.
      def text : String
        value
      end

      # :ditto:
      def text=(text : String)
        self.value = text
      end

      # Whether anyone is listening for `Event::TextChanged` (or its
      # user-edit sibling `Event::TextEdited`, emitted from the same sites),
      # used to skip building the events' payload when nobody would read it.
      #
      # The payload is `#buf_text` — for a document-backed buffer that is a full
      # `String` rebuild of the document, so the guard is worth having, and
      # `#emit_text_changed` defers even that to a handler's first read of
      # it. Call sites must keep `update!` and
      # `_update_cursor` *outside* the guard: rendering does not depend on
      # anyone observing the event.
      #
      # Caveat: `has_handlers?` inspects only the concrete handler lists, not
      # the `AnyEvent` list that `emit` also consults, so a listener
      # registered *purely* via `AnyEvent` stops seeing these at guarded
      # sites. That is the same trade-off already accepted for `Event::Key` at
      # `Window#emit_key_transition` (src/window_interaction.cr).
      private def text_change_observed? : Bool
        has_handlers?(Crysterm::Event::TextChanged) ||
          has_handlers?(Crysterm::Event::TextEdited)
      end

      # Emits `Event::TextChanged` and `Event::TextEdited` for a user edit,
      # with the text built once for both (`#text_change_value`).
      private def emit_text_changed : Nil
        return unless text_change_observed?
        value = text_change_value
        emit Crysterm::Event::TextChanged, value
        emit Crysterm::Event::TextEdited, value
      end

      # The payload `#emit_text_changed` gives both events: the text, built
      # only when a handler reads it (`Event::TextValue`), so an edit nobody
      # reads the text of costs nothing in the buffer's size. A buffer whose
      # text costs nothing to take (`FlatBuffer`) gives it as it is, so no
      # handler's own edit can show in it.
      private def text_change_value : String | Proc(String)
        text = nil
        -> { (t = text) ? t : (text = buf_text) }
      end

      # Set while the view runs an edit it tells of itself afterwards
      # (`#reporting_edit`).
      @_reporting_edit = false

      # Runs the block, a change the view makes to its document directly
      # (not through `#buf_insert`/`#buf_delete`) and then tells of itself
      # with its own `Event::TextChanged`, so that
      # `#emit_document_text_changed` does not tell of it a second time.
      private def reporting_edit(&)
        was = @_reporting_edit
        @_reporting_edit = true
        begin
          yield
        ensure
          @_reporting_edit = was
        end
      end

      # Set by `#note_document_text_change` for a change of the text the
      # view does not tell of itself, until `#emit_document_text_changed`
      # tells of it.
      @_document_text_changed = false

      # Notes a step of a change of the view's document (its
      # `Event::ContentsChanged`) that the view does not tell of itself: one
      # made by another view sharing the document, a `TextCursor`, or a
      # direct `TextDocument` call. A document-backed view calls it from its
      # `ContentsChanged` handler, after following the step; the change is
      # told of once, when it is finished (`#emit_document_text_changed`).
      # The view's own edits (`#as_self_edit`, `#reporting_edit`) are left to
      # the edit's own emit, so a view tells of a change once.
      #
      # Only changes of the text count (`ChangeKind::Edit` that moved
      # something, `Replace`): Qt's `contentsChanged` also fires for a
      # format applied, but Crysterm's views tell of no format change of
      # their own either, and a format-only `ContentsChanged` also stands
      # for a block's overlay changing (`TextBlock#user_state=`, a syntax
      # highlighter's formats).
      private def note_document_text_change(kind : TextDocument::ChangeKind, removed : Int32, added : Int32) : Nil
        return if @self_edit || @_reporting_edit
        return unless kind.replace? || (kind.edit? && (removed > 0 || added > 0))
        @_document_text_changed = true
      end

      # Emits `Event::TextChanged` for the change `#note_document_text_change`
      # noted, once for all its steps: a document-backed view calls it from
      # its document's `Event::ContentsChangeFinished`, the end of an edit
      # block or of a lone edit, so every view on a document tells of every
      # change to its text once, as Qt's do (`QWidgetTextControl` connects
      # the document's `contentsChanged`, emitted at an edit block's end, to
      # its `textChanged`). `Event::TextEdited` is not emitted: the change
      # was not this view's user's.
      private def emit_document_text_changed : Nil
        return unless @_document_text_changed
        @_document_text_changed = false
        return unless has_handlers?(Crysterm::Event::TextChanged)
        emit Crysterm::Event::TextChanged, text_change_value
      end

      # Last-notified caret/selection state, backing `#emit_caret_events`.
      @_last_caret_pos = 0
      @_last_selection : Range(Int32, Int32)? = nil

      # Emits `Event::CursorPositionChanged`/`Event::SelectionChanged` when
      # the caret or selection differs from the last check — the shared tail
      # of every user-facing interaction (keystroke, mouse, paste,
      # programmatic move), so call sites don't compare state themselves.
      # Change-guarded here rather than at each write to `@cursor_pos`, whose
      # transient intermediate values (e.g. a delete's collapse-then-insert)
      # are not observable positions.
      private def emit_caret_events : Nil
        if @cursor_pos != @_last_caret_pos
          @_last_caret_pos = @cursor_pos
          emit Crysterm::Event::CursorPositionChanged, @cursor_pos
        end
        sel = selection_range
        if sel != @_last_selection
          @_last_selection = sel
          emit Crysterm::Event::SelectionChanged
        end
      end

      # The shared tail of an edit or caret move made outside the keystroke
      # handler: when *changed*, keeps the caret on window on both axes
      # (`#_type_scroll`), then reports the caret events, then repaints and
      # moves the terminal caret. With *changed* false only the caret events
      # are reported. Safe without a window.
      private def settle_caret(changed : Bool = true) : Nil
        _type_scroll if changed
        emit_caret_events
        return unless changed
        update!
        _update_cursor
      end

      # Reports the text change since *before*, the text serialized before the
      # change (`nil` when nobody observes it, see `#text_change_observed?`):
      # when the text differs, emits `Event::TextChanged` and, for a user edit
      # (*edited*), `Event::TextEdited`, both with the new text. Returns
      # whether it did.
      private def report_text_change(before : String?, edited : Bool = true) : Bool
        return false unless before
        after = buf_text
        return false if after == before
        emit Crysterm::Event::TextChanged, after
        emit Crysterm::Event::TextEdited, after if edited
        true
      end

      # Inserts *str* at the cursor, replacing the selection if there is one —
      # exactly what typing the characters would do (Qt's `QLineEdit#insert`).
      #
      # Named `insert_text`, not `insert`: `Widget#insert` already means "insert a
      # child widget" (`Mixin::Children#insert`).
      def insert_text(str : String) : Nil
        # Nothing to insert and nothing to replace ⇒ no change, so no event and
        # no repaint (inserting `""` over a selection still deletes it).
        return if str.empty? && !selection?
        # Capped like every other interactive insert path (typing, Ctrl-V,
        # Ctrl-Y): Qt's `QLineEdit#insert` honors maxLength, and the bracketed
        # `Event::Paste` handler routes through here.
        had_selection = selection?
        before_size = buf_size
        insert_capped str
        # A full field with nothing selected inserted nothing: no event, no
        # repaint (with a selection the text always changed — it was deleted).
        return if !had_selection && buf_size == before_size
        # Paste and `#insert_text` count as user edits (Qt's `textEdited`
        # scope), unlike `value=`.
        emit_text_changed
        settle_caret
      end

      # Insertion-point position, as a codepoint index into the buffer
      # (`0..buf_size`). Setting `value=` externally moves it to the end.
      # Movement and deletion step over whole grapheme clusters under
      # `full_unicode?`, a single codepoint otherwise.
      @cursor_pos = 0

      def cursor_position : Int32
        @cursor_pos
      end

      # Sets the cursor position, clamped to the valid buffer range
      # (`0..buf_size`). Emits `Event::CursorPositionChanged` when it moved —
      # programmatic moves notify like interactive ones (Qt semantics).
      def cursor_position=(value : Int32) : Int32
        @cursor_pos = value.clamp(0, buf_size)
        emit_caret_events
        @cursor_pos
      end

      # Alias for `#cursor_position`. 327 call sites across the codebase use
      # this spelling; new code should prefer `#cursor_position`.
      def cursor_pos : Int32
        cursor_position
      end

      # Alias for `#cursor_position=`.
      def cursor_pos=(value : Int32) : Int32
        self.cursor_position = value
      end

      # The fixed end of a selection (a codepoint index into the buffer), or
      # `nil` when nothing is selected; `#cursor_pos` is the other, moving
      # end. A mouse drag and `Shift` + a movement key (arrows, `Home`/`End`,
      # `PageUp`/`PageDown` — Qt's `QTextCursor::KeepAnchor` moves, in a
      # read-only editor too) set and keep it; any other keystroke and an
      # external `value=` drop it.
      property selection_anchor : Int32? = nil

      # The selected range as `[lo, hi)` codepoint indices into the buffer, or
      # `nil` when nothing is selected (no anchor, or anchor and cursor coincide
      # — a plain click with no drag).
      def selection_range : Range(Int32, Int32)?
        return unless anchor = @selection_anchor
        lo, hi = anchor < cursor_pos ? {anchor, cursor_pos} : {cursor_pos, anchor}
        return if lo == hi
        lo...hi
      end

      # Whether anything is selected (Qt's `hasSelectedText`).
      def selection? : Bool
        !!selection_range
      end

      # The currently-selected substring of the buffer, or `""` when nothing is
      # selected.
      def selected_text : String
        (r = selection_range) ? buf_slice(r.begin, r.end) : ""
      end

      # Selects the whole buffer, parking the cursor at the end (Qt's
      # `selectAll`).
      def select_all : Nil
        @selection_anchor = 0
        @cursor_pos = buf_size
        @goal_col = nil
        emit_caret_events
        update!
      end

      # Drops the in-progress/completed mouse selection without moving the
      # cursor.
      def clear_selection : Nil
        @selection_anchor = nil
      end

      # Copies the selection to the application clipboard (Qt's `copy`;
      # the `Ctrl-C` key) and returns whether there was one to copy.
      def copy : Bool
        copy_selection
      end

      # Copies the selection and deletes it (Qt's `cut`; the `Ctrl-X` key):
      # returns whether there was one, and does nothing when read-only. The
      # edit is reported as `#insert_text` reports one.
      def cut : Bool
        return false if read_only?
        return false unless copy_selection
        report_edit { delete_selection }
        true
      end

      # Inserts the clipboard at the cursor, replacing the selection (Qt's
      # `paste`; the `Ctrl-V` key), unless read-only. Reported as
      # `#insert_text` is; an empty clipboard changes and reports nothing.
      def paste : Nil
        return if read_only?
        report_edit { paste_clipboard }
      end

      # Runs an edit (the block) made from outside the key handler and tells
      # of it as a keystroke's is told of: the caret kept on window,
      # `Event::TextChanged` and `TextEdited` when the text changed, the caret
      # events, a repaint and the terminal caret moved. The change test is
      # `#_listener`'s: with no selection to replace an edit changes the size,
      # so the text is serialized only when one was there.
      private def report_edit(&) : Nil
        before = selection? ? buf_text : nil
        before_size = buf_size
        yield
        changed = before ? buf_text != before : buf_size != before_size
        emit_text_changed if changed
        settle_caret changed
      end

      # Runs buffer edits made by an editing engine outside the widget — the
      # block's `#buf_insert`/`#buf_delete` calls, at positions it computed
      # itself — as one undo step (`#buf_edit_group`, Qt's edit block), and
      # tells of them as a keystroke's are told of: `Event::TextChanged` and
      # `TextEdited`, the caret events, a repaint, the caret kept on window.
      # The caller makes a change in the block (an empty edit is still told
      # of); the caret and the selection are clamped to the new text, and the
      # engine places them itself afterwards (`#set_caret`).
      # `Neovim::Handler` mirrors Neovim's edits through it.
      def apply_external_edit(&) : Nil
        buf_edit_group { yield }
        size = buf_size
        @cursor_pos = @cursor_pos.clamp(0, size)
        if a = @selection_anchor
          a = a.clamp(0, size)
          @selection_anchor = a == @cursor_pos ? nil : a
        end
        @goal_col = nil
        emit_text_changed
        settle_caret
      end

      # Puts the caret on *pos* and the selection's fixed end on *anchor*
      # (`nil` for no selection) together, both clamped to the buffer — Qt's
      # `setTextCursor` with a cursor that has (or has no) selection — and
      # keeps the caret on window, repainting and telling of what changed
      # (`Event::CursorPositionChanged`, `Event::SelectionChanged`).
      def set_caret(pos : Int32, anchor : Int32? = nil) : Nil
        size = buf_size
        pos = pos.clamp(0, size)
        anchor = anchor.try &.clamp(0, size)
        anchor = nil if anchor == pos
        return if pos == @cursor_pos && anchor == @selection_anchor
        @selection_anchor = anchor
        @cursor_pos = pos
        @goal_col = nil
        settle_caret
      end

      # Whether the widget holds one line of text, never a line break
      # (`Widget::LineEdit`) — what an editing engine driving the buffer
      # (`Neovim::Handler`) keeps to. False for the multi-line editors.
      def single_line? : Bool
        false
      end

      # While this widget is reading, Up/Down/Ctrl-U/Ctrl-D/PageUp/PageDown/Home/End
      # are editing keys routed to `#_listener`, so the `Mixin::Interactive` scroll
      # handler must stand down to avoid double-handling them (scrolling the
      # viewport AND moving the caret/killing text). Outside reading, viewer
      # scrolling is fine.
      def viewer_scroll_keys? : Bool
        !@_reading
      end

      # Max characters the user may type, `nil` for unlimited (Qt's
      # `QLineEdit#maxLength`). Enforced only for interactive input; `value=`
      # set programmatically is not truncated.
      property max_length : Int32? = nil

      # When true, interactive editing is disabled but the cursor can still move
      # and content can be scrolled/inspected (Qt's read-only mode). `value=`
      # still works programmatically.
      property? read_only : Bool = false

      # Whether typed characters replace the one under the caret instead of
      # being inserted before it — Qt's `QTextEdit#overwriteMode`. Off by
      # default; the Insert key toggles it (Qt leaves that binding to the
      # application; here it is built in, as in most editors). Overwriting stops at the end of a
      # line (the character after a line end is never consumed), a typed line
      # break always inserts, and typing over a selection replaces the
      # selection as in insert mode. Each overwritten character is one undo
      # step: the delete-and-insert pair is grouped.
      getter? overwrite_mode : Bool = false

      # :ditto: — emits `Event::OverwriteModeChanged` on an actual change.
      def overwrite_mode=(value : Bool) : Bool
        return value if value == @overwrite_mode
        @overwrite_mode = value
        emit Crysterm::Event::OverwriteModeChanged, value
        value
      end

      # Desired column for vertical (Up/Down) movement, as a codepoint offset
      # into the target real line. Set on the first Up/Down so that walking
      # across short lines and back preserves the original column, and cleared
      # by any other cursor movement or edit. `nil` means "no memory yet".
      @goal_col : Int32? = nil

      # Transient carrier for the `{real_line, col}` a keystroke's
      # `ensure_cursor_visible`/`_update_cursor` pair share, so `cursor_rowcol`
      # runs once per movement rather than twice. MUST be non-nil only for the
      # duration of that paired call, so no stale mapping leaks across keystrokes.
      @_pending_rowcol : Tuple(Int32, Int32)? = nil

      # Read-completion callbacks and the active key listener — internal read
      # machinery, no public accessors.
      @_done : Proc(String?, Nil)?
      @__done : Proc(String?, Nil)?
      @__listener : Proc(Crysterm::Event::KeyPress, Nil)?

      @ev_read_input_on_focus : ::EventHandler::Subscription?
      @ev_enter : ::EventHandler::Subscription?
      @ev_reading : ::EventHandler::Subscription?
      @ev_done_blur : ::EventHandler::Subscription?

      # Wires the cursor-following handlers and the optional Enter-to-read
      # accelerator. Call from `initialize` after `super`. `install_enter` installs
      # the Enter-to-read accelerator only when the caller explicitly asked for
      # `keys:`.
      private def setup_text_editing(input_on_focus = false, install_enter = false) : Nil
        on(Crysterm::Event::Resize) do
          _update_cursor
        end
        on(Crysterm::Event::Move) do
          _update_cursor
        end

        self.input_on_focus = input_on_focus

        if !@input_on_focus && install_enter
          @ev_enter = on(Crysterm::Event::KeyPress) do |e|
            next if @_reading
            if e.key.try &.==(Tput::Key::Enter)
              read_input
            end
          end
        end

        # A paste (bracketed paste, routed by the window to the focused widget)
        # inserts at the cursor exactly as typing it would. A read-only widget
        # leaves the event unaccepted, so it still propagates/falls back.
        # A handler installed ahead of this one that took the paste (an editing
        # engine driving the buffer, `Neovim::Handler`) keeps it from landing
        # twice.
        on(Crysterm::Event::Paste) do |e|
          next if e.accepted?
          next if read_only?
          insert_text sanitize_paste(e.content)
          e.accept
        end

        _setup_text_mouse
      end

      # C0 control characters (and DEL) that never belong in a pasted text
      # buffer — the same set `clean_content_chars` strips from painted
      # content, plus ESC. Tab and the line-ending chars are excluded here;
      # `#sanitize_paste` handles those itself.
      private PASTE_CONTROL_CHARS = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/

      # Adapts pasted text to what this widget can hold before it is
      # inserted: normalizes the line endings to `\n` as a document does
      # (`TextDocument.normalize_line_breaks`; terminals routinely translate
      # LF to CRLF or CR on paste) and drops stray C0 controls. The text is
      # otherwise taken as it is, but for what every insert goes through
      # (`#insertable_text`: a single-line field flattens the lines).
      private def sanitize_paste(text : String) : String
        text = TextDocument.normalize_line_breaks(text)
        text = text.gsub(PASTE_CONTROL_CHARS, "") if text.matches?(PASTE_CONTROL_CHARS)
        text
      end

      # Installs the click-to-position / drag-to-select mouse handler.
      #
      # A press moves the cursor to the clicked position and drops an anchor there.
      # It deliberately does NOT `#accept` the event: `Window#dispatch_mouse` still
      # needs to run its own default click-to-focus and emit `Event::Click`. This
      # handler owns only the cursor/selection side effect, not the click itself.
      #
      # A subsequent `Event::Mouse` reporting motion with a button still held
      # (`ev.button` is populated on `Move`, not just `Down`/`Up`) extends the
      # selection and repaints so the highlight tracks the drag live. Taking the
      # anchor lazily (`@selection_anchor ||=`) tolerates a drag whose initial
      # press this widget didn't see.
      private def _setup_text_mouse : Nil
        on(Crysterm::Event::Mouse) do |e|
          # A handler installed ahead of this one that took the event — a
          # press on a scroll area's ruler lifting a guide
          # (`AbstractScrollArea#install_guide_mouse`) — keeps the caret and
          # the selection out of it.
          next if e.accepted?
          if e.action.down?
            @goal_col = nil
            pos = position_at(e.x, e.y)
            clicks = window?.try(&.click_count) || 1
            if clicks >= 3
              # Triple-click selects the whole logical line. An empty span must
              # leave the anchor nil, never seed it at the caret — see the
              # single-click branch below.
              @cursor_pos = pos
              a = line_start_pos
              b = line_end_pos
              @selection_anchor = (a == b ? nil : a)
              @cursor_pos = b
            elsif clicks == 2
              # Double-click selects the word under the pointer. On non-word text
              # `word_bounds_at` returns an empty `{pos, pos}`, which must leave
              # the anchor nil — see the single-click branch below.
              a, b = word_bounds_at(pos)
              @selection_anchor = (a == b ? nil : a)
              @cursor_pos = b
            else
              @cursor_pos = pos
              # A plain click positions the caret with NO selection. An anchor
              # equal to the caret is a landmine: it reports as "no selection"
              # only while the caret sits on it, and the next cursor-moving edit
              # leaves it behind as a bogus range whose end can exceed the
              # now-shorter value, crashing `#delete_selection` with an IndexError.
              # The drag path seeds the anchor lazily on first motion instead.
              @selection_anchor = nil
            end
            # Capture the mouse so a drag that leaves our bounds keeps extending
            # the selection (released on button-up in `Window#dispatch_mouse`).
            window?.try &.capture_mouse(self)
            # Reflect the reposition/selection ourselves rather than relying on
            # `dispatch_mouse`'s click-to-focus render, which is skipped when
            # `focus_on_click?` is off. `paint` repositions the terminal caret via
            # `_update_cursor` too.
            emit_caret_events
            update!
          elsif e.action.move? && !e.button.none? && focused?
            # Extend the selection to the pointer. If the pointer is past the
            # vertical edge, scroll first so the drag can select off-window
            # content (`scrolled` also forces a repaint even if the mapped
            # position didn't change).
            scrolled = autoscroll_for_drag e.y
            pos = position_at(e.x, e.y)
            next if pos == @cursor_pos && @selection_anchor && !scrolled
            @goal_col = nil
            @selection_anchor ||= @cursor_pos
            @cursor_pos = pos
            emit_caret_events
            update!
            e.accept
          end
        end
      end

      # The maximum visible content-row index for the viewport described by *lpos*.
      # Each caller applies its own `.clamp` tail, whose first operand differs.
      private def max_content_row(lpos) : Int32
        (lpos.yl - lpos.yi) - ivertical - 1
      end

      # During a drag-select, scrolls one row when the pointer is past the top or
      # bottom of the visible content, so the selection can extend beyond the
      # viewport. Returns whether it scrolled. No-op for a non-scrollable widget.
      # Uses the same row geometry as `#position_at`.
      private def autoscroll_for_drag(y : Int32) : Bool
        return false unless @scrollable
        lpos = @lpos || coords
        return false unless lpos
        max_line = max_content_row(lpos)
        raw = y - lpos.yi - itop
        before = @child_base
        if raw < 0
          scroll(-1)
        elsif raw > max_line
          scroll(1)
        end
        @child_base != before
      end

      # A text editor's "scrollable right now" is a real content-vs-height overflow
      # test, not the `@shrink_to_fit` always-scrollable short-circuit inherited
      # from `Input`, which would show an `AsNeeded` vertical bar even when the
      # content fits.
      def overflows_y?
        content_overflows_height?
      end

      # Reserves one extra right-edge column beyond the scroll bar's so the caret
      # has somewhere to sit at the end of a full-width line.
      def content_margin_x : Int32
        super + 1
      end
    end
  end
end

require "./text_editing/geometry"
require "./text_editing/hard_wrap"
require "./text_editing/input"
