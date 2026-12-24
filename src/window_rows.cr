module Crysterm
  class Window
    # Window rows and cells

    # A single screen cell.
    #
    # `Cell` carries no data of its own: it is a lightweight, stack-allocated
    # handle holding a reference to its owning `Row` and its column index. All
    # reads and writes go straight to the row's parallel arrays (`attrs`,
    # `chars`) and the sparse grapheme overlay.
    #
    # This keeps the contiguous-array memory layout (~2.7x faster than a
    # heap-allocated `class Cell`) while preserving the familiar
    # `line[x].attr = ...` mutation API used throughout rendering and drawing.
    #
    # Graphemes: the common case — one codepoint per cell — is stored directly
    # in `chars : Array(Char)` for speed. A cell holding a multi-codepoint
    # **grapheme cluster** (e.g. base + combining mark) keeps its *base*
    # codepoint in `chars` and the full cluster in the row's sparse `graphemes`
    # overlay (allocated lazily). A **wide** (2-column) grapheme occupies two
    # cells: the grapheme cell and a following *continuation* cell
    # (`CONTINUATION` sentinel) the draw loop emits nothing for. Legacy
    # (non-`full_unicode`) rendering never creates overlay or continuation
    # cells, so its fast path is unchanged.
    struct Cell
      include Comparable(self)

      # Sentinel stored in `chars` for the trailing cell of a wide grapheme. The
      # draw loop emits nothing for it — the wide glyph already advanced the
      # cursor by two columns. NUL never appears in real content (control chars
      # are stripped by `process_content`).
      CONTINUATION = '\0'

      def initialize(@row : Row, @index : Int32)
      end

      def attr : Int64
        @row.attrs.unsafe_fetch(@index)
      end

      # The cell's primary codepoint: the character itself for a single-codepoint
      # cell, the *base* codepoint of a cluster, or `CONTINUATION` for the
      # trailing cell of a wide grapheme.
      def char : Char
        @row.chars.unsafe_fetch(@index)
      end

      def attr=(value : Int64) : Int64
        @row.attrs.unsafe_put(@index, value)
        value
      end

      # Sets a single codepoint, dropping any grapheme-cluster overlay this cell
      # had — and any hyperlink: every content write clears the link overlay,
      # so a link exists only while a link-aware writer keeps re-asserting it
      # via `#link=`. Cheap on the legacy hot path: with no overlays, both
      # deletes are just nil checks.
      def char=(value : Char) : Char
        @row.chars.unsafe_put(@index, value)
        @row.delete_grapheme @index
        @row.delete_link @index
        value
      end

      # The cell's full grapheme cluster as a `String`: the overlay cluster if
      # present, else the single codepoint (`""` for a continuation cell).
      #
      # NOTE: this always allocates (an overlay clone or `char.to_s`). On hot
      # paths prefer `#grapheme_overlay` (nil, no alloc, for single-codepoint
      # cells) or `#grapheme_eq?` (allocation-free comparison).
      def grapheme : String
        if g = @row.grapheme_at?(@index)
          g
        else
          c = @row.chars.unsafe_fetch(@index)
          c == CONTINUATION ? "" : c.to_s
        end
      end

      # Stores a grapheme cluster. A single-codepoint value is kept inline in
      # `chars`; a multi-codepoint cluster keeps its base codepoint inline and
      # the whole cluster in the overlay. Marking the trailing cell of a wide
      # grapheme as a continuation is the caller's responsibility
      # (`#continuation!`).
      def grapheme=(value : String) : String
        if value.size <= 1
          @row.chars.unsafe_put(@index, value.empty? ? CONTINUATION : value[0])
          @row.delete_grapheme @index
        else
          @row.chars.unsafe_put(@index, value[0])
          @row.set_grapheme @index, value
        end
        @row.delete_link @index
        value
      end

      # The overlay cluster for this cell, or `nil` if it holds at most one
      # codepoint. Used for fast, allocation-free equality on the diff path.
      def grapheme_overlay : String?
        @row.grapheme_at?(@index)
      end

      # Whether this cell's grapheme equals `value`, without materializing the
      # cell's own grapheme as a `String` first. Mirrors `grapheme == value`,
      # but on the common single-codepoint cell does only a `Char` compare — no
      # allocation — as befits a per-cell diff guard.
      def grapheme_eq?(value : String) : Bool
        if g = @row.grapheme_at?(@index)
          g == value
        else
          c = @row.chars.unsafe_fetch(@index)
          if c == CONTINUATION
            value.empty?
          elsif value.size == 1
            value[0] == c
          else
            false
          end
        end
      end

      # Whether this is the trailing cell of a wide grapheme (draw emits nothing).
      def continuation? : Bool
        @row.chars.unsafe_fetch(@index) == CONTINUATION
      end

      # Marks this cell as the continuation of the preceding wide grapheme.
      # Clears any hyperlink, like every content write; a linked wide glyph's
      # writer re-asserts the link on both cells.
      def continuation! : Nil
        @row.chars.unsafe_put(@index, CONTINUATION)
        @row.delete_grapheme @index
        @row.delete_link @index
      end

      # The cell's OSC 8 hyperlink id (an index into the owning window's link
      # registry); `0` = no link.
      def link : UInt16
        @row.link_at(@index)
      end

      # Sets the cell's hyperlink id (`0` clears). Marks the column dirty on a
      # real change, so a link-only change (same glyph and attr, different
      # target) still reaches the terminal. Call *after* the content write —
      # `char=`/`grapheme=`/`continuation!` clear the link overlay.
      def link=(id : UInt16) : UInt16
        if @row.link_at(@index) != id
          id == 0 ? @row.delete_link(@index) : @row.set_link(@index, id)
          @row.mark_dirty @index
        end
        id
      end

      # Display width of this cell in terminal columns (0 for a continuation
      # cell, 1 or 2 otherwise).
      #
      # The common single-codepoint cell takes the `Char` overload of
      # `Unicode.width`, avoiding the `String` allocation `grapheme` (`c.to_s`)
      # would incur — called once per cell in the draw loop. Only a real
      # multi-codepoint cluster needs the `String` path, where VS16/
      # regional-indicator promotion can apply.
      def width : Int32
        if g = @row.grapheme_at?(@index)
          ::Crysterm::Unicode.width g
        else
          c = @row.chars.unsafe_fetch(@index)
          c == CONTINUATION ? 0 : ::Crysterm::Unicode.width(c)
        end
      end

      # Cell-vs-cell equality compares *values* (attr + grapheme), not handle
      # identity, so cells from different rows (e.g. `@lines` vs `@flushed_lines`) can
      # be diffed during drawing.
      #
      # Fast path: compares `attr` and the base `char` first, then the overlay
      # references. For the common single-codepoint cell both overlays are
      # `nil`, so no `String` is allocated.
      def ==(other : Cell)
        attr == other.attr && char == other.char && grapheme_overlay == other.grapheme_overlay
      end

      # Cell-vs-tuple equality compares cell *values* (attr + char). Drives the
      # diffing renderer's unchanged-cell skips and write guards. A cell holding
      # a multi-codepoint cluster is never equal to a single-char tuple, so such
      # writes are not skipped.
      #
      # The `legacy_cell_eq` compile flag forces this to constant-false for A/B
      # benchmarking against a full-repaint path (the tuple compare never
      # matches, so every frame fully repaints).
      def ==(other : Tuple(Int64, Char))
        {% if flag?(:legacy_cell_eq) %}
          false
        {% else %}
          attr == other[0] && char == other[1] && grapheme_overlay.nil?
        {% end %}
      end

      def <=>(other : Cell)
        if (d = attr <=> other.attr) == 0
          if (d2 = char <=> other.char) == 0
            (grapheme_overlay || "") <=> (other.grapheme_overlay || "")
          else
            d2
          end
        else
          d
        end
      end

      def <=>(other : Tuple(Int64, Char))
        if (d = attr <=> other[0]) == 0
          char <=> other[1]
        else
          d
        end
      end

      # Writes *attr*/*char* into this cell only when they differ from what it
      # already holds (a grapheme-cluster overlay always counts as differing,
      # see `#==(Tuple)`), and marks the column dirty on a real change.
      @[AlwaysInline]
      def set_if_changed(attr : Int64, char : Char) : Nil
        if self != {attr, char}
          self.attr = attr
          self.char = char
          @row.mark_dirty @index
        end
      end

      # Marks this cell's column dirty, narrowing the owning row's dirty range
      # to include it — unlike a plain `line.dirty = true`, which conservatively
      # widens to the whole row. For callers that mutate a cell directly.
      @[AlwaysInline]
      def mark_dirty : Nil
        @row.mark_dirty @index
      end
    end

    # A single screen row.
    #
    # Storage is two parallel arrays (`attrs` of `Int64`, `chars` of `Char`)
    # rather than an array of cell objects, giving a contiguous, cache-friendly
    # layout for per-cell scans in rendering and drawing. `Indexable(Cell)`
    # provides `[]`, `[]?`, `each`, etc.; indexing returns a `Cell` handle into
    # this row.
    #
    # Multi-codepoint grapheme clusters are kept in a sparse `@graphemes`
    # overlay (index -> cluster), allocated only when a cluster is stored, so
    # rows of plain text carry no extra memory.
    #
    # NOTE: backed by plain `Array`s + `Indexable(Cell)` rather than subclassing
    # `Array(Cell)`. Subclassing a stdlib generic is deprecated and promotes
    # every `Array(Cell)` in the program (including unrelated shards) to the
    # virtual type `Array(Cell)+`, producing confusing compile errors far from
    # here.
    class Row
      include Indexable(Cell)

      getter dirty = false

      # Inclusive range of columns changed since the last `draw`, so the draw
      # diff can scan only `[dirty_min, dirty_max]` instead of the whole row.
      # Empty when not dirty (`min > max`). A writer that knows the column it
      # changed calls `#mark_dirty(x)` to narrow it; a plain `dirty = true`
      # widens to the full row — the safe default for un-converted writers.
      # `Int32::MAX` as `dirty_max` means "to end of row".
      getter dirty_min : Int32 = Int32::MAX
      getter dirty_max : Int32 = Int32::MIN

      # Plain dirty toggle. Setting `true` conservatively marks the *whole* row
      # dirty (full-width scan); setting `false` clears the range. Column-aware
      # writers should prefer `#mark_dirty`.
      def dirty=(value : Bool) : Bool
        @dirty = value
        if value
          @dirty_min = 0
          @dirty_max = Int32::MAX
        else
          @dirty_min = Int32::MAX
          @dirty_max = Int32::MIN
        end
        value
      end

      # Marks column *x* dirty, widening the dirty range to include it. Multiple
      # writers in a frame union naturally (min/max), and a prior full
      # `dirty = true` stays full. Inlined: called per changed cell in the
      # render hot loops.
      @[AlwaysInline]
      def mark_dirty(x : Int32) : Nil
        @dirty = true
        @dirty_min = x if x < @dirty_min
        @dirty_max = x if x > @dirty_max
      end

      # Marks the inclusive column range `[lo, hi]` dirty — the batch form of
      # `#mark_dirty` for a writer that sweeps a contiguous run of cells (one
      # call per row instead of one per cell). An empty range (`lo > hi`) is a
      # no-op, so clip-derived bounds can be passed unchecked; *hi* past the
      # row's last cell is fine — the draw scan clamps to the row width, as it
      # already must for `dirty = true`'s `Int32::MAX`.
      @[AlwaysInline]
      def mark_dirty_range(lo : Int32, hi : Int32) : Nil
        return if lo > hi
        @dirty = true
        @dirty_min = lo if lo < @dirty_min
        @dirty_max = hi if hi > @dirty_max
      end

      getter attrs : Array(Int64)
      getter chars : Array(Char)

      # Sparse overlay of multi-codepoint grapheme clusters (cell index ->
      # cluster). Lazily allocated; nil for rows holding only single codepoints.
      @graphemes : Hash(Int32, String)? = nil

      # Sparse overlay of OSC 8 hyperlink ids (cell index -> id in the owning
      # window's link registry). Lazily allocated; nil for rows with no linked
      # cells — the common case, so per-cell probes on hot paths are a nil check.
      @links : Hash(Int32, UInt16)? = nil

      def initialize
        @attrs = Array(Int64).new
        @chars = Array(Char).new
      end

      # Reserves capacity for `initial_capacity` cells but creates an empty
      # (size 0) row. The `cell` argument is accepted but ignored, matching an
      # `Array(Cell).new(capacity, cell)` signature.
      def initialize(initial_capacity : Int, cell = nil)
        @attrs = Array(Int64).new initial_capacity
        @chars = Array(Char).new initial_capacity
      end

      def size
        @attrs.size
      end

      def unsafe_fetch(index : Int) : Cell
        Cell.new self, index.to_i32
      end

      # Whether this row carries any multi-codepoint grapheme-cluster overlay.
      # Lets a per-cell consumer skip the `grapheme_at?` hash probe on the
      # common all-single-codepoint row.
      def has_graphemes? : Bool
        if g = @graphemes
          !g.empty?
        else
          false
        end
      end

      # The overlay grapheme cluster stored at `index`, or nil.
      def grapheme_at?(index : Int) : String?
        @graphemes.try &.[index.to_i32]?
      end

      # Stores a multi-codepoint cluster at `index` (allocating the overlay on
      # first use).
      def set_grapheme(index : Int, value : String) : Nil
        (@graphemes ||= {} of Int32 => String)[index.to_i32] = value
      end

      # Drops any overlay cluster at `index`. Cheap when no overlay exists.
      def delete_grapheme(index : Int) : Nil
        @graphemes.try &.delete(index.to_i32)
      end

      # Whether this row has any hyperlinked cell. Lets the draw loop skip
      # the per-cell link probes on the common link-free row.
      def has_links? : Bool
        if l = @links
          !l.empty?
        else
          false
        end
      end

      # The hyperlink id stored at `index`; `0` = no link.
      def link_at(index : Int) : UInt16
        @links.try(&.[index.to_i32]?) || 0_u16
      end

      # Yields the hyperlink id of every linked cell.
      def each_link(& : UInt16 ->) : Nil
        @links.try &.each_value { |id| yield id }
      end

      # Stores hyperlink id *id* at `index` (allocating the overlay on first use).
      def set_link(index : Int, id : UInt16) : Nil
        (@links ||= {} of Int32 => UInt16)[index.to_i32] = id
      end

      # Drops any hyperlink at `index`. Cheap when no overlay exists.
      def delete_link(index : Int) : Nil
        @links.try &.delete(index.to_i32)
      end

      # Turns the cell at *x* into a thin-shadow cell: *glyph* in the color of
      # the untouched backdrop over a background darkened by *alpha*, the
      # whole weighted by *opacity* against what was there. Flags are cleared so
      # the glyph isn't bold/underlined, and like `Cell#char=` it drops the
      # cluster and link overlays.
      def shade_with_glyph(x : Int32, glyph : Char, alpha, opacity : Float64 = 1.0) : Nil
        base = @attrs.unsafe_fetch x
        shaded = Attr.pack(0_i64, Attr.bg(base), Attr.bg(Colors.blend(base, alpha: alpha)))
        shaded = Colors.blend(shaded, base, opacity) if opacity < 1.0
        return if base == shaded && @chars.unsafe_fetch(x) == glyph && grapheme_at?(x).nil?
        @attrs.unsafe_put x, shaded
        @chars.unsafe_put x, glyph
        delete_grapheme x
        delete_link x
        mark_dirty x
      end

      # Resets every cell to *attr*/*char* (and drops any grapheme/link
      # overlay). Used to clear a `Plane`'s buffer to its transparent sentinel
      # each frame.
      def clear_to(attr : Int64, char : Char) : Nil
        @attrs.fill attr
        @chars.fill char
        @graphemes.try &.clear
        @links.try &.clear
      end

      # Appends a default (empty) cell.
      def push : Nil
        @attrs.push DEFAULT_ATTR
        @chars.push DEFAULT_CHAR
      end

      # Appends a cell with the given attr/char.
      def push(attr : Int64, char : Char) : Nil
        @attrs.push attr
        @chars.push char
      end

      # Removes the last cell (and any overlays it carried).
      def pop : Nil
        delete_grapheme(@attrs.size - 1)
        delete_link(@attrs.size - 1)
        @attrs.pop
        @chars.pop
      end
    end

    # Whether the cell buffers already match the device's current size, i.e.
    # `alloc`/`realloc` would be a no-op. The `|| 0` keeps an unallocated
    # window (empty `@lines`) comparing as a mismatch so it still reallocs.
    protected def buffers_match_device? : Bool
      @lines.size == aheight && (@lines[0]?.try(&.size) || 0) == awidth
    end

    # Allocates screen buffers (a new pending/staging buffer and a new output buffer).
    #
    # `dirty` means lines must be redrawn: re-creates the cell grid from
    # scratch rather than adjusting the size of the existing one.
    #
    # :nodoc: internal; kept public because the render/draw specs drive it.
    def alloc(*, dirty = false)
      # NOTE dirty=true is mostly used during resize to empty all cells, because
      # `clear_last_rendered_pos` doesn't clear the correct area on resize (it
      # sees the resized values by the time it runs). This may mask an
      # underlying bug rather than be the real fix.
      old_height = @lines.size
      new_height = aheight

      old_width = @lines[0]?.try(&.size) || 0
      new_width = awidth

      if !dirty
        do_clear = false
      else
        do_clear = true
        # BOTH buffers must be reset: `add_row` below pushes to both, so
        # resetting one alone leaves them misaligned and corrupts the frame diff.
        @lines = Array(Row).new aheight
        @flushed_lines = Array(Row).new aheight
        old_height = 0
        old_width = 0
      end

      # If nr. of columns has changed, adjust width in existing rows
      if old_width != new_width
        do_clear = true

        Math.min(old_height, new_height).times do |i|
          adjust_width @lines[i], old_width, new_width, dirty
          adjust_width @flushed_lines[i], old_width, new_width, dirty
          @lines[i].dirty = dirty
          @flushed_lines[i].dirty = dirty
        end
      end

      # If nr. of rows has changed, add or remove rows as appropriate. New rows
      # have their columns created from scratch.
      if (diff = new_height - old_height) != 0
        do_clear = true
        if diff > 0
          diff.times do
            add_row dirty
          end
        elsif diff < 0
          (diff * -1).times do
            remove_row
          end
        end
      end

      # A full-screen clear is only correct when we own the whole screen; an
      # inline window must never wipe the terminal. It must still erase its own
      # region, though: `@flushed_lines` is now blank, so blank new cells compare equal
      # and the frame diff skips them, leaving whatever the terminal physically
      # shows there in place.
      #
      # On a shared device, only the device-active window may touch the
      # physical terminal: a non-active sibling's realloc (each window drains
      # its own debounced resize fiber) would wipe the active window's freshly
      # painted frame, whose `@flushed_lines` still claims the content is on
      # screen — so its next frame diff emits nothing and the terminal stays
      # blank. A non-active window is fully repainted via `Application#activate`
      # anyway, so it never needs the physical clear; the buffer resets above
      # stay unconditional. Nor may a hidden window (`#hide`), which has
      # handed the terminal back: `#show` repaints it whole.
      if do_clear && @visible && device_active_window?
        note_overdraw_all
        if @alternate
          tput.clear
        else
          erase_physical_rows render_row_offset, render_row_offset + aheight
        end
      end
    end

    @[AlwaysInline]
    private def add_row(dirty)
      push_row @lines, dirty
      push_row @flushed_lines, dirty
    end

    # Appends one fresh, width-adjusted row to *buf*, marked `dirty`.
    @[AlwaysInline]
    private def push_row(buf, dirty)
      col = Row.new awidth
      adjust_width col, 0, awidth, dirty
      buf.push col
      buf[-1].dirty = dirty
    end

    @[AlwaysInline]
    private def remove_row
      @lines.pop
      @flushed_lines.pop
    end

    @[AlwaysInline]
    private def adjust_width(line, old_width, new_width, dirty)
      diff = new_width - old_width
      if diff > 0
        diff.times do
          line.push
        end
      elsif diff < 0
        (diff * -1).times do
          line.pop
        end
      end
    end

    # Reallocates screen buffers and clear the screen.
    #
    # :nodoc: internal (like `#alloc`), but kept public: the in-tree benchmarks
    # drive it directly to reset the frame model between measured runs.
    def realloc
      alloc dirty: true
      # Both cell buffers are now blank, so the in-memory frame model matches
      # nothing: a selective composite with an empty dirty set would "succeed"
      # while repainting nothing, leaving the next render a blank-vs-blank
      # no-op. Force a full re-composite (no-op when damage tracking is off).
      damage_force_full
    end
  end
end
