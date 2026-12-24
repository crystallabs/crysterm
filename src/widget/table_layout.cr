module Crysterm
  # Shared column-sizing and cell-padding logic for the table widgets
  # (`Widget::Table` and `Widget::ListTable`).
  #
  # This is a *content* layout: unlike the child-arranging engines under
  # `Layout` (which position child widgets), it lays out cell text *inside* a
  # single widget's own content, so it is mixed into the table widgets rather
  # than installed as a `Widget#layout`.
  #
  # The including widget must provide an `@rows` instance variable
  # (`Array(Array(String))`); everything else used here (`@maxes`, `column_spacing`,
  # `cell_align`, the cell-border flags) is defined by the module itself, and
  # `@width`/`#str_width`/`#clean_tags` are inherited from `Widget`.
  module TableLayout
    # Sort direction for `Widget::ListTable#sort_by_column`. Declared on the
    # shared `TableLayout` mixin (rather than on `ListTable` alone) so a future
    # sortable `Widget::Table` could reuse it too.
    enum SortOrder
      Ascending
      Descending
    end

    # Computed per-column widths, filled in by `#compute_column_widths`.
    @maxes = [] of Int32

    # Per-cell display widths, indexed in parallel with `@rows`
    # (`@cell_widths[ri][ci]` is the width of `@rows[ri][ci]`). Filled in by the
    # very pass `#compute_column_widths` already makes over every cell to build
    # `@maxes`, so `#render_row` can hand each width to `#pad_cell_to` instead of
    # having it re-derive one (a `clean_tags` PCRE2 pass plus a width walk) per
    # cell. Without it `#rows=` would measure every cell twice, and
    # `ListTable#reslice_rows` would re-measure all N×M cells on every
    # horizontal-scroll tick even though `@maxes` was a cache hit.
    #
    # Lifetime is exactly `@maxes`'s: both are (re)built together in
    # `#compute_column_widths` and by nothing else, so any input that
    # invalidates one invalidates the other. The one extra dependency is the row
    # *order*, which `Widget::ListTable#apply_sort` permutes behind
    # `#compute_column_widths`'s back; it calls `#reorder_cell_widths` to keep
    # the two in step. Mutating `@rows` in place (rather than through `#rows=`)
    # is unsupported — it leaves `@maxes` stale too.
    @cell_widths = [] of Array(Int32)

    # Whether `@maxes` needs recomputing. `#compute_column_widths` runs every
    # `paint` but depends only on `@rows`, `@width` and `@column_spacing`,
    # which change exclusively through `#rows=` and `#column_spacing=` — both
    # of which set this. Skips the per-frame re-scan of every cell when
    # nothing relevant changed.
    @maxes_dirty : Bool = true

    # The `{@width, ihorizontal, @column_spacing, interior width}` under which
    # `@maxes` was last computed. `ihorizontal` (border/padding insets) has no
    # setter that trips `@maxes_dirty` and changes silently when the CSS cascade
    # first runs (after the constructor's `#rows=`, with no `Resize` since the
    # outer `@width` is unchanged), so the dirty flag alone would leave the
    # fixed-width slack distributed over the pre-cascade interior; a percent
    # width's interior moves with the parent. Comparing the key recomputes
    # exactly when a dependency moved; for content-sized tables `@width` is nil
    # and the key stays stable, so the cache still hits every frame.
    @maxes_key : Tuple(Dim | Int32 | String?, Int32, Int32, Int32?)? = nil

    # Extra padding added to each column when the table is sized to its
    # content (i.e. when no fixed `width` is set).
    getter column_spacing : Int32 = 2

    # Setting `column_spacing` invalidates the cached column widths and schedules
    # the repaint that lays the columns out again.
    def column_spacing=(value : Int32)
      @column_spacing = value
      @maxes_dirty = true
      update!
      value
    end

    # The `@maxes` the widget's current text was padded to. Compared by identity:
    # `#compute_column_widths` builds a new array exactly when it recomputes.
    @text_maxes : Array(Int32)?

    # Recomputes the column widths for the coming paint and, when they moved,
    # yields to have the text padded to them. The interior of a table with an
    # explicit width shrinks after its text was built once the CSS cascade
    # supplies a border or padding; separators drawn at the new widths over text
    # padded to the old ones would cut into the cells.
    protected def relayout_columns(& : ->) : Nil
      compute_column_widths
      yield unless @maxes.empty? || @maxes.same?(@text_maxes)
    end

    # Marks the cached column widths (`@maxes`) stale so the next
    # `#compute_column_widths` recomputes them.
    def invalidate_column_widths
      @maxes_dirty = true
    end

    # When true (default), internal cell borders are drawn between cells. When
    # false, only the outer border (if any) is drawn.
    property? cell_borders : Bool = true

    # When true, internal cell-border junctions take the background color of
    # the cell they sit in, rather than the border background.
    property? fill_cell_borders : Bool = false

    # Horizontal alignment of cell text *within its column*. Kept separate from
    # the widget's own `@align`: for `Table`, box align must stay top-left so it
    # doesn't pad every line to the full box width and defeat shrink-to-content
    # sizing; for `ListTable`, it decouples cell alignment from list-item
    # alignment.
    Crystallabs::Helpers::Enums.enum_property cell_align : Tput::AlignFlag = Tput::AlignFlag::Center

    # Computes per-column widths from the current `@rows`. When an explicit
    # `width` (fixed or percent) is set and large enough, the slack is
    # distributed evenly across columns; otherwise each column is sized to its
    # widest cell plus `@column_spacing`.
    def compute_column_widths
      inner = explicit_inner_width
      key = {@width, ihorizontal, @column_spacing, inner}
      return @maxes if !@maxes_dirty && @maxes_key == key
      @maxes_dirty = false
      @maxes_key = key

      @maxes = [] of Int32
      @cell_widths = [] of Array(Int32)
      return @maxes if @rows.empty?

      maxes = [] of Int32
      cell_widths = Array(Array(Int32)).new @rows.size
      @rows.each do |row|
        widths = Array(Int32).new row.size
        row.each_with_index do |cell, i|
          while maxes.size <= i
            maxes << 0
          end
          clen = cell_width cell
          widths << clen
          maxes[i] = clen if maxes[i] < clen
        end
        cell_widths << widths
      end
      @cell_widths = cell_widths
      return @maxes if maxes.empty?

      # Minimum width of a rendered row: column contents, one separator
      # between each pair, plus the trailing spare column. This must match
      # `#row_width` exactly (`maxes.sum + maxes.size`).
      min_row = maxes.sum + maxes.size

      # Columns fill the box interior (inside border/padding), so slack must be
      # distributed against `@width - ihorizontal`, not the full outer `@width`.
      # Targeting the full width leaves `row_width` one short, and `Table#rows=`'s
      # `@width = row_width + ihorizontal` then grows the table by `ihorizontal -
      # 1` columns per call — a feedback loop.
      if inner && inner >= min_row
        missing = inner - min_row
        per = missing // maxes.size
        rem = missing % maxes.size
        maxes = maxes.map_with_index do |max, i|
          i == maxes.size - 1 ? max + per + rem : max + per
        end
      else
        maxes = maxes.map { |max| max + @column_spacing }
      end

      @maxes = maxes
    end

    # The interior content width when an explicit `width` is set, i.e. the box
    # width minus the border/padding insets the columns render inside of. A
    # non-numeric width (a percentage) resolves against the parent, so it has
    # no value until the widget is on a window.
    private def explicit_inner_width : Int32?
      case w = @width
      when Int32 then w - ihorizontal
      when Nil   then nil
      else            window? ? awidth - ihorizontal : nil
      end
    end

    # Visible display width of a cell in terminal columns, with `{...}` tags
    # and SGR sequences stripped (they occupy no columns once rendered).
    # Measuring the raw string would over-count tagged cells, throwing off
    # column widths and the border separators positioned from them.
    def cell_width(cell : String) : Int32
      str_width clean_tags(cell)
    end

    # Renders one row of cells into a string, padding each cell to its column
    # width and separating columns with a single space.
    #
    # *first_col* drops the leading columns; the default `0` renders the whole
    # row. The emitted row begins at column *first_col* with no leading
    # separator.
    #
    # A trailing space is appended so the row is one column wider than its
    # visible content: `Widget#base_render`'s draw loop (`while x < xl - 1`) never
    # paints the final content column, so without this spare column a last
    # cell filled to its full width would lose its last character.
    # `#row_width` accounts for this extra column.
    # *row_index* is *row*'s position in `@rows`; passing it lets the row reuse
    # the per-cell widths `#compute_column_widths` already measured
    # (`@cell_widths`) instead of re-measuring every cell. It is validated
    # against the row's column count, so a cache built for different data is
    # simply ignored rather than mis-padding the row.
    protected def render_row(row : Array(String), first_col : Int32 = 0, row_index : Int32? = nil) : String
      widths = row_index ? @cell_widths[row_index]? : nil
      widths = nil if widths && widths.size != row.size

      String.build do |str|
        ci = first_col
        while ci < row.size
          str << ' ' unless ci == first_col
          clen = widths.try &.[ci]
          pad_cell_to(str, row[ci], @maxes[ci]? || clen || cell_width(row[ci]), clen)
          ci += 1
        end
        str << ' '
      end
    end

    # Re-permutes `@cell_widths` so it stays parallel with `@rows` after the
    # including widget reorders rows without going through
    # `#compute_column_widths` (`Widget::ListTable#apply_sort`). *order* holds,
    # for each new row position, the index the row previously sat at. A length
    # mismatch means the cache no longer describes these rows at all, so it is
    # dropped (callers then fall back to measuring).
    protected def reorder_cell_widths(order : Array(Int32)) : Nil
      widths = @cell_widths
      return if widths.empty?
      if order.size != widths.size
        @cell_widths = [] of Array(Int32)
        return
      end
      @cell_widths = order.map { |i| widths[i] }
    end

    # The display width of a rendered row (see `#render_row`), including the
    # inter-column separators and the trailing spare column.
    def row_width : Int32
      @maxes.sum + (@maxes.size - 1) + 1
    end

    # Display column at which each table column *starts* in a full `#render_row`
    # output: `offsets[c] = @maxes[0...c].sum + c` (`+ c` for the one-column
    # separators before it). `offsets.size == @maxes.size`.
    def column_start_offsets : Array(Int32)
      offs = [] of Int32
      acc = 0
      @maxes.each do |m|
        offs << acc
        acc += m + 1
      end
      offs
    end

    # Maps each interior text-column x to the `@maxes` column index it falls in,
    # packing columns left-to-right from *start_col* (inclusive) starting at
    # display column *base_x* (the left content inset, `ileft`). Resolves a
    # per-cell CSS style from an x position.
    def col_for_x(start_col : Int32, base_x : Int32) : Hash(Int32, Int32)
      map = {} of Int32 => Int32
      cx = base_x
      (start_col...@maxes.size).each do |col_i|
        max = @maxes[col_i]
        (cx...cx + max).each { |xpos| map[xpos] = col_i }
        # Skip the single inter-column separator `#render_row` emits between
        # cells, or the mapping drifts left by one cell per preceding column. The
        # separator cell itself stays unmapped (a gridline gap).
        cx += max + 1
      end
      map
    end

    # Cached x→column map from `#col_for_x`, rebuilt only when `@maxes`, `ileft`
    # or *first_col* changes — its callers run every frame and would otherwise
    # rebuild the `Hash` each time.
    #
    # *first_col* is `0` for `Table` (maps every column) and `@first_col` for
    # `ListTable` (maps from its first horizontally-visible column).
    @col_for_x_cache : Hash(Int32, Int32)? = nil
    @col_for_x_cache_maxes : Array(Int32)? = nil
    @col_for_x_cache_ileft : Int32 = -1
    @col_for_x_cache_first_col : Int32 = -1

    protected def cached_col_for_x(first_col : Int32 = 0) : Hash(Int32, Int32)
      cached = @col_for_x_cache
      if cached.nil? || !@maxes.same?(@col_for_x_cache_maxes) ||
         ileft != @col_for_x_cache_ileft || first_col != @col_for_x_cache_first_col
        cached = @col_for_x_cache = col_for_x(first_col, ileft)
        @col_for_x_cache_maxes = @maxes
        @col_for_x_cache_ileft = ileft
        @col_for_x_cache_first_col = first_col
      end
      cached
    end

    # Pads/clips a single cell's text to `width` columns according to the widget's
    # horizontal alignment, returning the result as a new `String`. Prefer
    # `#pad_cell_to` on the render path, which writes straight into the row
    # builder without this intermediate allocation.
    def pad_cell(cell : String, width : Int32) : String
      String.build { |io| pad_cell_to io, cell, width }
    end

    # Writes *cell*, padded/clipped to *width* columns per the widget's horizontal
    # alignment, straight to *io* — no per-cell `String` (and, on the clip path,
    # no `graphemes` array / per-grapheme `String`) intermediates. The hot path:
    # called per cell per row rebuild, i.e. N×M times per `#rows=`.
    #
    # *clen* is *cell*'s display width when the caller already knows it (from
    # `@cell_widths`); `nil` measures it here, keeping `#pad_cell`'s public path
    # unchanged.
    protected def pad_cell_to(io : IO, cell : String, width : Int32, clen : Int32? = nil) : Nil
      clen ||= cell_width cell
      align = cell_align

      if clen < width
        # Distribute padding per alignment; for centered text an odd remainder
        # goes to the right side.
        pad = width - clen
        left =
          if align.h_center?
            pad // 2
          elsif align.right?
            pad
          else
            0
          end
        left.times { io << ' ' }
        io << cell
        (pad - left).times { io << ' ' }
      elsif clen > width
        # Trim by accumulating display width until the content fits `width`
        # columns: from the front for centered/right-aligned text, from the end
        # otherwise. Wide (CJK/emoji) graphemes count as 2 columns under
        # `full_unicode?`, so trimming by grapheme width (not character count)
        # keeps wide-char cells aligned. Graphemes are never split. The kept
        # run is emitted as a single `byte_slice` view — no per-grapheme copies.
        fu = full_unicode?
        if align.h_center? || align.right?
          # Keep the trailing `width` columns: drop leading graphemes until the
          # remaining suffix fits. The maximal such suffix is what's left after
          # the smallest leading run whose width reaches `clen - width`.
          drop = clen - width
          acc = 0
          start_byte = 0
          cell.each_grapheme do |g|
            break if acc >= drop
            acc += fu ? Unicode.width(g) : g.size
            start_byte += g.bytesize
          end
          io << cell.byte_slice(start_byte)
        else
          # Keep the leading `width` columns: drop trailing graphemes.
          io << cell.byte_slice(0, Unicode.leading_byte_len(cell, width, fu))
        end
      else
        io << cell
      end
    end

    # Normalizes arbitrary row data into rows of string cells.
    protected def normalize_rows(rows) : Array(Array(String))
      return [] of Array(String) unless rows
      rows.map(&.map(&.to_s))
    end

    # Applies the optional cell-border/padding constructor options, each only when
    # explicitly given (`nil` leaves the default). Ivars are assigned directly
    # (not via `column_spacing=`) since the following `#rows=` rebuilds the cache
    # anyway.
    protected def init_cell_options(column_spacing : Int32?, cell_borders : Bool, fill_cell_borders : Bool) : Nil
      column_spacing.try { |v| @column_spacing = v }
      @cell_borders = cell_borders
      @fill_cell_borders = fill_cell_borders
    end

    # Normalizes *rows* into `@rows` and recomputes the cached column widths.
    # Returns `false` when the table ends up with no columns, so a `#rows=`
    # caller can early-return on an empty table via
    # `return unless reload_rows(rows)`.
    protected def reload_rows(rows) : Bool
      @rows = normalize_rows rows
      invalidate_column_widths
      compute_column_widths
      !@maxes.empty?
    end

    # Interior extent of the rendered table for *coords*: the box origin
    # (`xi`, `yi`) plus the content `width`/`height` reaching the right/bottom
    # insets. Destructure as `xi, yi, width, height = border_extent(coords)`.
    #
    # Describes the whole table, including what a scrolled ancestor hides: *coords*
    # is clamped to the ancestor's viewport, but grid lines belong at their place
    # in the table. Painting code clips to *coords* itself.
    protected def border_extent(coords) : Tuple(Int32, Int32, Int32, Int32)
      xi = coords.xi - coords.hidden_left
      yi = coords.yi - coords.hidden_top
      {xi, yi, coords.xl + coords.hidden_right - xi - iright, coords.yl + coords.hidden_bottom - yi - ibottom}
    end

    # The part of `#border_extent`'s interior that may be painted, as the
    # half-open offset ranges `{x_from, x_to, y_from, y_to}` from its origin.
    # Leaves out what an ancestor hides and what lies left of or above the screen,
    # where a negative index would wrap to the far end of the buffer.
    protected def visible_interior(coords) : Tuple(Int32, Int32, Int32, Int32)
      xi, yi, width, height = border_extent coords
      {
        Math.max(ileft, Math.max(coords.xi, 0) - xi), Math.min(width, coords.xl - xi),
        Math.max(itop, Math.max(coords.yi, 0) - yi), Math.min(height, coords.yl - yi),
      }
    end

    # The attribute for an internal cell-border junction: either the plain
    # border attribute, or (with `fill_cell_borders`) the border
    # flags/foreground laid over the existing cell's background.
    protected def junction_attr(battr : Int64, over : Int64) : Int64
      return battr unless fill_cell_borders?
      Attr.pack Attr.flags(battr), Attr.fg(battr), Attr.bg(over)
    end

    # Walks the interior grid rows `1...limit` of a rendered table, yielding
    # each already-fetched buffer line together with its grid-row offset *ry*
    # (row *ry* sits at buffer row `base_row + ry`). The shared row walk of
    # `Table#draw_grid_runs` (whose grid doubles every table row, `base_row` its
    # content-origin grid top) and `ListTable#draw_borders` (one row per item,
    # `base_row` the content origin).
    #
    # Rows outside *coords* — hidden by a scrollable / `overflow: Hidden`
    # ancestor while the buffer still holds them — are skipped, as are rows above
    # the screen: `Indexable#[]?` would map a negative row to the far end of the
    # buffer.
    protected def each_interior_grid_line(lines, base_row : Int32, limit : Int32,
                                          coords, &) : Nil
      ry = 1
      while ry < limit
        row = base_row + ry
        break if row >= coords.yl
        if row < 0 || row < coords.yi
          ry += 1
          next
        end
        line = lines[row]?
        break unless line
        yield line, ry
        ry += 1
      end
    end

    # Walks the internal column boundaries (the junction cell after each
    # visible column) on a single already-fetched grid *line*, accumulating
    # display position `rx` across visible columns starting at *start_col*
    # (`0` for `Table`, `@first_col` for `ListTable`'s scrolled viewport), and
    # yields each boundary's in-buffer cell. The shared walking loop under
    # `#draw_vertical_separators` and the tee/cross junction rows of
    # `Table#draw_borders` / `ListTable#draw_borders`.
    #
    # `rx` is the pure within-content column offset (0 == first content
    # column); the boundary after column `mi` sits at content offset
    # `sum(maxes[..mi])`. It is addressed at `xi + ileft + rx` — content
    # begins at the left inset, so an `xi + rx + 1` form would assume
    # `ileft == 1` and hit the cells of a bordered+padded table one cell short
    # of the boundaries they divide. *xi* is the box's left edge.
    #
    # The walk stops once a boundary would fall at/past the right content edge:
    # *width* (as `#border_extent` returns it) still includes the left inset the
    # boundary is painted past, so comparing bare `rx` would overshoot the
    # content edge by `ileft` columns on a padded/bordered table.
    #
    # Only boundaries within *coords* are yielded. One left of the screen
    # (negative absolute column) is skipped too — `Indexable#[]?` would wrap it to
    # the row's right end.
    protected def each_junction_cell(line, xi : Int32, coords, width : Int32,
                                     start_col : Int32 = 0, &) : Nil
      rx = 0
      (start_col...(@maxes.size - 1)).each do |mi|
        rx += @maxes[mi]
        break if rx >= width - ileft
        ax = xi + ileft + rx
        break if ax >= coords.xl
        if ax >= 0 && ax >= coords.xi && (cell = line[ax]?)
          yield cell
        end
        rx += 1
      end
    end

    # Draws the internal `│` vertical cell separators on a single already-fetched
    # grid `line` (see `#each_junction_cell` for the walk/clip semantics). Each
    # separator uses `junction_attr` so `fill_cell_borders` shows through.
    protected def draw_vertical_separators(line, xi : Int32, battr : Int64, coords,
                                           width : Int32, start_col : Int32 = 0) : Nil
      g_v = glyph Glyphs::Role::LineVertical
      each_junction_cell(line, xi, coords, width, start_col) do |cell|
        cell.attr = junction_attr(battr, cell.attr)
        cell.char = g_v
        cell.mark_dirty
      end
    end

    # Stamps the top/bottom edge junctions — `┬` on the top border row, `┴` on
    # the bottom, falling back to a `│` continuation when that border side is
    # absent — at each internal column boundary of an edge grid *line*. The
    # shared tee-row body of `Table#draw_borders` / `ListTable#draw_borders`;
    # walk/clip semantics per `#each_junction_cell`.
    protected def draw_edge_junctions(line, xi : Int32, battr : Int64, coords,
                                      width : Int32, top : Bool, start_col : Int32 = 0) : Nil
      border = style.border_view
      tier = glyph_tier
      g_v = Glyphs[Glyphs::Role::LineVertical, tier]
      g_tee = Glyphs[top ? Glyphs::Role::JunctionTeeTop : Glyphs::Role::JunctionTeeBottom, tier]
      visible = top ? border.top > 0 : border.bottom > 0
      each_junction_cell(line, xi, coords, width, start_col) do |cell|
        cell.attr = battr
        cell.char = visible ? g_tee : g_v
        cell.mark_dirty
      end
    end
  end
end
