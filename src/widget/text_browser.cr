require "uri"
require "./text_edit"

module Crysterm
  class Widget
    # A read-only rich-text viewer with link navigation (Qt `QTextBrowser <
    # QTextEdit`).
    #
    # Anchors in the document are enumerable via `#links`. While reading
    # (focused input), `Tab`/`Shift-Tab` cycle link focus (rendered inverse,
    # scrolled into view), `Enter` activates the focused link, and a mouse
    # click on a link activates it directly. Activation emits
    # `Event::AnchorClick` — and, when a `#loader` is set and `#open_links?`
    # is true, follows the link through `#source=`.
    #
    # Same-document anchors work too: a `#fragment` is split off the URL and
    # resolved against `TextDocument#outline`, so `[Install](#install)` — and
    # the links a `TextToc` generates — scroll to the matching heading without
    # consulting the loader (`#goto_anchor`).
    #
    # Navigation history: `#source=` records every successful load;
    # `Backspace` / `#backward` and `#forward` move through it (Qt's
    # `backward()`/`forward()`), each entry remembering the reading position it
    # was left at. Loading is delegated to `#loader`, a
    # `String -> TextDocument?` — the toolkit has no resource system, so the
    # application decides what a URL means (Qt `loadResource` analog):
    #
    # ```
    # tb = Widget::TextBrowser.new parent: s, width: 60, height: 20
    # tb.loader = ->(url : String) { TextDocument.from_markdown(File.read(url)) }
    # tb.source = "README.md"
    # tb.on(Event::AnchorClick) { |e| Log.info { "followed #{e.url}" } }
    # ```
    class TextBrowser < TextEdit
      # A link found in the document: absolute position range + destination.
      record Link, from : Int32, to : Int32, url : String

      # Resolves a source URL to a document (Qt `loadResource` analog).
      # Without one, `#source=` and link-following do nothing beyond the
      # `AnchorClick` event.
      property loader : Proc(String, TextDocument?)?

      # Whether activating a link follows it via `#source=` (Qt
      # `openLinks`). The `AnchorClick` event is emitted either way.
      property? open_links = true

      # Whether a double click, rather than a single one, follows an anchor —
      # the single/double-click choice desktop environments offer, which Qt
      # has not. On, the first click lands as on ordinary text (caret
      # placement) and the second within `Config.mouse_double_click_interval`
      # activates, the word selection it would have made cleared.
      property? double_click_links : Bool = false

      getter source : String?

      # Visited sources, each with the reading position it was left at.
      @history = [] of {String, Int32}
      @future = [] of {String, Int32}
      @links = [] of Link
      @links_revision = -1
      @focused_link = -1
      @link_sel : ExtraSelection?

      def initialize(input_on_focus = false, read_only = true, document : TextDocument? = nil, **input)
        super(**input, input_on_focus: input_on_focus, read_only: read_only, document: document)

        # Pointer activation: a click on an anchor — the second of a double
        # click under `#double_click_links?` — follows it, when links are
        # enabled. Not `#accept`ed, so click-to-focus
        # still works. `text_hit_x` must gate first: `position_at` *clamps*
        # and `anchor_at` resolves a line-end position to the preceding
        # char's format, so without the exact hit-test a click on empty space
        # would activate a trailing link.
        on(Crysterm::Event::Mouse) do |e|
          if e.action.down? && links_enabled? && (window?.try(&.click_count) || 1) == (@double_click_links ? 2 : 1)
            if (x = text_hit_x(e.x, e.y)) && (url = anchor_at(position_at(x, e.y)))
              # A double click is also the text's word selection, which ran
              # first and was reported; the click was the link's, so the
              # selection goes, and that is reported too.
              if @double_click_links
                clear_selection
                emit_caret_events
              end
              activate_link url
            end
          end
        end
      end

      # Links of the current document, in document order (anchors spanning
      # several fragments coalesce; per block).
      def links : Array(Link)
        refresh_links if @links_revision != @doc_revision
        @links
      end

      # The 0-based index of the keyboard-focused link, -1 for none.
      getter focused_link : Int32

      # Emits `Event::AnchorClick` for *url* and — with `#open_links?` —
      # navigates to it.
      #
      # A cross-document URL needs a `#loader`, since the toolkit has no
      # resource system. A bare `#fragment` does not: it resolves against the
      # document already shown, so TOC and in-page links work in a browser that
      # was handed a document directly.
      def activate_link(url : String) : Nil
        emit Crysterm::Event::AnchorClick, url
        return unless open_links?
        self.source = url if @loader || TextBrowser.sanitize_location(url)[0].empty?
      end

      # Splits a location into its path and its `#`-fragment, either of which
      # may be empty (Qt has no analogue; mirrors Textual's
      # `Markdown.sanitize_location`). The fragment excludes the `#`.
      #
      # `"guide.md#install"` → `{"guide.md", "install"}`,
      # `"#install"` → `{"", "install"}`, `"guide.md"` → `{"guide.md", ""}`.
      def self.sanitize_location(url : String) : {String, String}
        if i = url.index('#')
          {url[0, i], url[(i + 1)..]}
        else
          {url, ""}
        end
      end

      # Scrolls to the heading whose outline anchor is *name* (a leading `#` is
      # accepted and ignored), returning whether one was found. The heading
      # lands on the viewport's top row, as a browser lands a fragment link
      # (clamped by the scroll at the document's end), not merely in view.
      #
      # Anchors come from `TextDocument#outline`, which derives and stores them
      # once per revision — so a jump is a lookup, not a re-slug of the whole
      # document.
      def goto_anchor(name : String) : Bool
        name = name.lchop('#')
        return false if name.empty?
        # A link written by another tool may percent-encode a non-ASCII anchor;
        # ours are stored raw, so compare both ways.
        decoded = name.includes?('%') ? URI.decode(name) : name
        entry = document.outline.find { |e| e.anchor == name || e.anchor == decoded }
        return false unless entry
        @cursor_pos = document.block_position(entry.block)
        clear_selection
        process_content        # the row map is rebuilt at paint time; measure now
        scroll_cursor_to_row 0 # the heading on the top row
        emit_caret_events
        true
      end

      # Navigates to *url*: loads its path through `#loader`, replaces the
      # document, records history and emits `Event::SourceChanged`. A URL the
      # loader declines (nil) leaves everything unchanged.
      #
      # A `#fragment` is split off first and resolved against the loaded
      # document. A URL with no path — a bare `"#install"` — or one whose path
      # is already loaded is an in-document jump: the loader is not consulted
      # and the document is not replaced.
      def source=(url : String?) : String?
        return @source = nil if url.nil?
        if url == @source
          # Re-following the current location (the same outline entry twice,
          # after reading on) jumps back to its anchor — no history step, the
          # location did not change.
          anchor = TextBrowser.sanitize_location(url)[1]
          goto_anchor(anchor) unless anchor.empty?
          return url
        end
        prev = @source
        prev_pos = @cursor_pos
        if navigate(url, nil)
          prev.try { |s| @history << {s, prev_pos} }
          @future.clear
        end
        url
      end

      def backward_available? : Bool
        !@history.empty?
      end

      def forward_available? : Bool
        !@future.empty?
      end

      # Navigates one step back in the visited-source history (Qt
      # `backward()`; the `Backspace` key). Returns whether it moved.
      #
      # History entries carry the reading position they were left at, so going
      # back returns to the spot rather than to the top of the document — which
      # matters now that following a same-document anchor is itself a history
      # step.
      def backward : Bool
        entry = @history.last? || return false
        here = @source
        here_pos = @cursor_pos
        return false unless navigate(entry[0], entry[1])
        @history.pop
        here.try { |s| @future << {s, here_pos} }
        true
      end

      # Inverse of `#backward`. Returns whether it moved.
      def forward : Bool
        entry = @future.last? || return false
        here = @source
        here_pos = @cursor_pos
        return false unless navigate(entry[0], entry[1])
        @future.pop
        here.try { |s| @history << {s, here_pos} }
        true
      end

      # Moves keyboard link focus by *dir* (±1), wrapping, highlighting the
      # link and scrolling it into view. False when the document has no links.
      def focus_link(dir : Int32) : Bool
        ls = links
        return false if ls.empty?
        @focused_link =
          if @focused_link < 0
            dir > 0 ? 0 : ls.size - 1
          else
            (@focused_link + dir) % ls.size
          end
        l = ls[@focused_link]
        @cursor_pos = l.from
        clear_selection
        ensure_cursor_visible
        update_link_highlight
        emit_caret_events
        true
      end

      # Moves keyboard link focus to the next link (wrapping). False when the
      # document has no links.
      def focus_next_link : Bool
        focus_link(1)
      end

      # Moves keyboard link focus to the previous link (wrapping). False when the
      # document has no links.
      def focus_previous_link : Bool
        focus_link(-1)
      end

      # Browser keys: `Tab`/`Shift-Tab` cycle links, `Enter` activates the
      # focused one, `Backspace` goes back (in place of the read-only page
      # up, as in `QTextBrowser`). The read-only navigation keys of every
      # text edit apply otherwise (`Mixin::TextEditing#effective_key`): Space
      # pages forward, and `Enter` with no link focused moves down a line.
      # With `#links_enabled?` off, the link keys fall through like any other.
      def _listener(e)
        if k = e.key
          case k
          when Tput::Key::Tab
            if links_enabled?
              e.accept
              return focus_link(1)
            end
          when Tput::Key::ShiftTab
            if links_enabled?
              e.accept
              return focus_link(-1)
            end
          when Tput::Key::Enter
            if links_enabled? && @focused_link >= 0 && (l = links[@focused_link]?)
              e.accept
              return activate_link(l.url)
            end
          when Tput::Key::Backspace, Tput::Key::CtrlH
            e.accept
            return backward
          end
        end
        super
      end

      def document=(doc : TextDocument)
        drop_link_focus
        super
      end

      # Content replaced wholesale (`#set_markdown`, `#value=`) holds none
      # of the links there were: the keyboard link focus goes with them.
      private def on_contents_change(pos : Int32, removed : Int32, added : Int32, kind : TextDocument::ChangeKind) : Nil
        drop_link_focus if kind.replace?
        super
      end

      # Switching links off also drops any keyboard link focus (and its
      # inverse highlight); `#links` keeps enumerating either way.
      def links_enabled=(v : Bool) : Bool
        drop_link_focus unless v
        super
      end

      # The screen column of the character drawn at the absolute screen point
      # (*x*, *y*) — its first one, for a wide character hit on its second
      # cell, which `#position_at` rounds to the position after it — or nil
      # when the point is not exactly on a display row's text. `#position_at`'s
      # coordinate math but *without* its clamping: a click below the last
      # display row, on a margin row, left of the text, or at/past the row's
      # text end is a miss.
      private def text_hit_x(x : Int32, y : Int32) : Int32?
        lpos = coords
        return unless lpos

        max_line = max_content_row(lpos)
        row = y - lpos.yi - itop
        return if row < 0 || row > max_line

        # The clip-aware row origin, as `#position_at` maps the row.
        rl = row + lpos.base
        return if rl < 0 || rl >= @wrapped_lines.size
        return if @row_meta[rl]?.try(&.margin)

        col = x - lpos.xi - ileft - row_text_x_offset(rl)
        return if col < 0

        # `@wrapped_lines[rl]` is the painted row text (already tab-expanded, and in
        # non-wrap mode already horizontally sliced to the viewport), so its
        # display width is exactly the painted run the click must fall inside.
        text = @wrapped_lines[rl]? || ""
        return unless col < str_width(text)
        x - col + str_width(head_within(text, col))
      end

      # The URL under document position *pos*, or nil. Resolved block-local,
      # so a click past a line's end can't pick up the *next* block's
      # leading anchor.
      private def anchor_at(pos : Int32) : String?
        doc = document
        loc = doc.block_at(pos)
        bi = loc.index
        off = loc.offset
        b = doc.blocks[bi]
        if off < b.size
          b.typing_format_at(off + 1).anchor_href
        elsif off > 0
          b.typing_format_at(off).anchor_href
        end
      end

      # Moves to *url*, loading it only when its path differs from the one
      # already shown, then places the caret: at *restore* when replaying a
      # history entry, otherwise at the URL's anchor. Returns whether it moved
      # — false only when the loader declines, which leaves everything
      # unchanged.
      private def navigate(url : String, restore : Int32?) : Bool
        path, anchor = TextBrowser.sanitize_location(url)
        current = @source.try { |s| TextBrowser.sanitize_location(s)[0] }
        if path.empty? || path == current
          @source = url
          emit Crysterm::Event::SourceChanged, url
        else
          doc = @loader.try(&.call(path)) || return false
          show_document(doc, url)
        end
        if restore
          @cursor_pos = restore.clamp(0, document.size)
          clear_selection
          ensure_cursor_visible
          emit_caret_events
        elsif !anchor.empty?
          goto_anchor(anchor)
        end
        true
      end

      private def show_document(doc : TextDocument, url : String) : Nil
        drop_link_focus
        self.document = doc
        @source = url
        emit Crysterm::Event::SourceChanged, url
      end

      private def drop_link_focus : Nil
        @focused_link = -1
        @link_sel.try { |sel| @extra_selections.delete(sel) }
        @link_sel = nil
      end

      # Replaces the internal focused-link `ExtraSelection` (inverse video).
      private def update_link_highlight : Nil
        @link_sel.try { |sel| @extra_selections.delete(sel) }
        @link_sel = nil
        if l = links[@focused_link]?
          c = TextCursor.new(document, l.from)
          c.set_position(l.to, :keep_anchor)
          sel = ExtraSelection.new(c, TextCharFormat.new(inverse: true))
          @link_sel = sel
          @extra_selections << sel
        end
        update
        update! if window?
      end

      private def refresh_links : Nil
        @links_revision = @doc_revision
        @links = [] of Link
        pos = 0
        document.blocks.each do |b|
          open_url = nil
          start = 0
          acc = 0
          b.fragments.each do |f|
            url = f.format.anchor_href
            if url != open_url
              if ou = open_url
                @links << Link.new(pos + start, pos + acc, ou)
              end
              open_url = url
              start = acc
            end
            acc += f.size
          end
          if ou = open_url
            @links << Link.new(pos + start, pos + acc, ou)
          end
          pos += b.size + 1
        end
        @focused_link = -1 if @focused_link >= @links.size
      end
    end
  end
end
