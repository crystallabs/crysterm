module Crysterm
  # An editing position (with optional selection) in a `TextDocument`, and
  # the API every document mutation routes through (Qt `QTextCursor`).
  #
  # A cursor is `position` plus `anchor`; they differ while a selection
  # exists. Cursors register with their document and are adjusted on every
  # edit — including edits made through *other* cursors — so any number can
  # stay live on one document (Qt's invariant; registration is weak, so
  # dropping a cursor needs no explicit cleanup).
  #
  # Document-level cursors know blocks, not visual lines: `StartOfLine` ==
  # `StartOfBlock` and `Up`/`Down` move by block preserving the block-local
  # column. Wrapped-line motion and sticky visual columns belong to the
  # viewing widget. Tables are structure-transparent to vertical moves
  # (border rows are skipped; a landing snaps into a cell), and
  # `NextCell`/`PreviousCell`/`NextRow`/`PreviousRow` move cell-wise.
  class TextCursor
    enum MoveMode
      # Move the anchor along with the position (no selection) — Qt
      # `MoveAnchor`, the default.
      MoveAnchor
      KeepAnchor
    end

    # Movement operations. Qt's duplicate names — `Left`/`PreviousCharacter`
    # and friends — are distinct members that behave identically, as in Qt.
    enum MoveOperation
      NoMove
      Start
      End
      Left
      PreviousCharacter
      Right
      NextCharacter
      WordLeft
      PreviousWord
      WordRight
      NextWord
      StartOfLine
      StartOfBlock
      EndOfLine
      EndOfBlock
      StartOfWord
      EndOfWord
      PreviousBlock
      NextBlock
      Up
      Down
      # Table moves (Qt): to the start of the adjacent cell's text, reading
      # order, wrapping across rows; fail outside a table's data cells and at
      # the table's edge.
      NextCell
      PreviousCell
      # To the same column of the adjacent data row; fail at the table's
      # first/last row.
      NextRow
      PreviousRow
    end

    enum SelectionType
      WordUnderCursor
      LineUnderCursor
      BlockUnderCursor
      Document
    end

    getter document : TextDocument
    getter position : Int32 = 0
    getter anchor : Int32 = 0

    # Whether the cursor keeps its position when text is inserted exactly at
    # it, rather than moving along past the new text (Qt
    # `keepPositionOnInsert`, default false). Text inserted before the
    # position always moves it, text inserted after never does; only the
    # position is kept, the anchor moves as it would (as in Qt). Useful for
    # a cursor marking a place — where a search started, say — that an
    # insertion there should leave in front of the new text.
    property? keep_position_on_insert : Bool = false

    # Typing format set by `set_char_format`/`merge_char_format` without a
    # selection (Qt: the cursor's current character format). Consumed by the
    # next `insert_text`; movement clears it.
    @pending_format : TextCharFormat?

    def initialize(@document : TextDocument, position : Int32 = 0)
      @position = @anchor = position.clamp(0, @document.size)
      @document.register_cursor(self)
    end

    # A cursor selecting `[from, to)`: anchor at *from*, position at *to* —
    # the short spelling of construct + `set_position` × 2 (see also
    # `TextDocument#cursor`).
    def initialize(@document : TextDocument, from : Int32, to : Int32)
      @anchor = from.clamp(0, @document.size)
      @position = to.clamp(0, @document.size)
      @document.register_cursor(self)
    end

    def set_position(pos : Int32, mode : MoveMode = :move_anchor) : Nil
      @pending_format = nil
      @position = pos.clamp(0, @document.size)
      @anchor = @position if mode.move_anchor?
    end

    # `=`-setter spelling of the plain (non-anchored) `#set_position`; use
    # `#set_position(pos, mode)` for the anchored form.
    def position=(pos : Int32) : Nil
      set_position(pos)
    end

    # Performs `op` `n` times (Qt `movePosition`). Returns true when all `n`
    # movements were possible; the cursor still moves as far as it can.
    def move_position(op : MoveOperation, mode : MoveMode = :move_anchor, n : Int32 = 1) : Bool
      target = @position
      moved_all = true
      n.times do
        step = one_move(target, op)
        if step.nil?
          moved_all = false
          break
        end
        target = step
      end
      set_position(target, mode)
      moved_all
    end

    # === Selection ===

    def selection? : Bool
      @position != @anchor
    end

    def selection_start : Int32
      Math.min(@position, @anchor)
    end

    def selection_end : Int32
      Math.max(@position, @anchor)
    end

    def clear_selection : Nil
      @anchor = @position
    end

    # Selects a unit around the cursor (Qt `QTextCursor::select`). `select` is
    # not reserved for method definitions (`Enumerable#select` exists); only
    # unqualified in-class calls need the `self.` prefix.
    def select(type : SelectionType) : Nil
      case type
      when .document?
        set_position(0)
        set_position(@document.size, :keep_anchor)
      when .word_under_cursor?
        from, to = word_bounds
        set_position(from)
        set_position(to, :keep_anchor)
      else # LineUnderCursor / BlockUnderCursor — identical at document level
        bi = block_number
        bp = @document.block_position(bi)
        set_position(bp)
        set_position(bp + @document.blocks[bi].size, :keep_anchor)
      end
    end

    def select_all : Nil
      self.select :document
    end

    # Selected plain text, block separators as `'\n'` (Qt uses U+2029 and
    # converts at the widget boundary; we keep `'\n'` throughout).
    def selected_text : String
      @document.plain_text(selection_start, selection_end)
    end

    # Selected content with formats, for rich copy.
    def selection : TextDocumentFragment
      @document.copy_fragment(selection_start, selection_end)
    end

    # === Position queries ===

    def block_number : Int32
      @document.block_at(@position).index
    end

    def position_in_block : Int32
      @document.block_at(@position).offset
    end

    # Alias of `#position_in_block` (Qt exposes both `positionInBlock` and
    # `columnNumber` for the same value).
    def column_number : Int32
      position_in_block
    end

    def block : TextBlock
      @document.blocks[block_number]
    end

    def at_start? : Bool
      @position == 0
    end

    def at_end? : Bool
      @position == @document.size
    end

    def at_block_start? : Bool
      position_in_block == 0
    end

    def at_block_end? : Bool
      position_in_block == block.size
    end

    # === Editing ===

    # Inserts at the cursor, replacing any selection (one undo step); the
    # cursor ends after the inserted text. Format precedence: explicit
    # argument, then pending typing format, then inherited.
    def insert_text(text : String, format : TextCharFormat? = nil) : Nil
      format ||= @pending_format
      if selection?
        # Through `edit` (not a manual begin/end pair): a raise mid-edit must
        # still close the macro, or undo/redo is disabled for good. The
        # trailing `nil` pins the generic block type: these editing methods
        # call each other inside `edit` blocks, and the resulting inference
        # cycle is unsolvable for the compiler in some compilation orders.
        @document.edit do
          remove_selected_text
          @document.insert_text(@position, text, format)
          nil
        end
      else
        @document.insert_text(@position, text, format)
      end
    end

    # Inserts a formatted fragment at the cursor, replacing any selection —
    # one undo step (Qt `insertFragment`). The cursor ends after the inserted
    # content.
    def insert_fragment(frag : TextDocumentFragment) : Nil
      if selection?
        @document.edit do
          remove_selected_text
          @document.insert_fragment(@position, frag)
          nil # pins the block type — see `#insert_text`
        end
      else
        @document.insert_fragment(@position, frag)
      end
    end

    # Inserts *html* at the cursor as a formatted fragment, replacing any
    # selection — one undo step (Qt `insertHtml`). Wraps `#insert_fragment`
    # over `TextDocumentFragment.from_html`.
    def insert_html(html : String) : Nil
      insert_fragment(TextDocumentFragment.from_html(html))
    end

    # Inserts *markdown* at the cursor as a formatted fragment, replacing any
    # selection — one undo step (Qt has no direct analogue; mirrors
    # `#insert_html`). Wraps `#insert_fragment` over
    # `TextDocumentFragment.from_markdown`, without its source lines
    # (`TextBlock#source_line`): they count from the snippet's start, and the
    # document's stay in order (`TextDocument#block_from_source_line`).
    def insert_markdown(markdown : String) : Nil
      frag = TextDocumentFragment.from_markdown(markdown)
      frag.blocks.each(&.source_line=(nil))
      insert_fragment(frag)
    end

    # Inserts *tags* markup (the toolkit's home interchange format — see
    # `TextTags`) at the cursor as a formatted fragment, replacing any
    # selection — one undo step. Completes the `insert_html`/`insert_markdown`
    # trio. Wraps `#insert_fragment` over `TextDocumentFragment.from_tags`.
    def insert_tags(tags : String) : Nil
      insert_fragment(TextDocumentFragment.from_tags(tags))
    end

    # Ends the current block and starts a new one (Qt `insertBlock`),
    # optionally formatting the new block. When *char_format* is given it becomes
    # the typing format for text inserted *into* the new block — the two-argument
    # `insertBlock(blockFormat, charFormat)` Qt overload — applied after the split
    # so the whole operation is one undo step.
    def insert_block(block_format : TextBlockFormat? = nil, char_format : TextCharFormat? = nil) : Nil
      if block_format
        @document.edit do
          insert_text("\n")
          @document.apply_block_format(@position, @position, block_format)
          nil # pins the block type — see `#insert_text`
        end
      else
        insert_text("\n")
      end
      # Char format applies to text typed in the new block: set it as the pending
      # typing format after the split (Qt semantics), like `#set_char_format`.
      @pending_format = char_format if char_format
    end

    def remove_selected_text : Nil
      return unless selection?
      @document.remove(selection_start, selection_end - selection_start)
    end

    # Delete forward (the Del key); removes the selection instead when one exists.
    def delete_char : Nil
      if selection?
        remove_selected_text
      elsif @position < @document.size
        @document.remove(@position, 1)
      end
    end

    # Delete backward (Backspace); removes the selection instead when one exists.
    def delete_previous_char : Nil
      if selection?
        remove_selected_text
      elsif @position > 0
        @document.remove(@position - 1, 1)
      end
    end

    # === Formats ===

    # Format typing at this position would get: the pending format if set,
    # else the preceding character's.
    def char_format : TextCharFormat
      @pending_format || @document.typing_format_at(@position)
    end

    def block_format : TextBlockFormat
      block.block_format
    end

    # Replaces the char format of the selection; without a selection, sets
    # the typing format for the next insert (Qt semantics).
    def set_char_format(format : TextCharFormat) : Nil
      if selection?
        @document.apply_char_format(selection_start, selection_end, format)
      else
        @pending_format = format
      end
    end

    # `=`-setter spelling of `#set_char_format`.
    def char_format=(format : TextCharFormat) : Nil
      set_char_format(format)
    end

    # Merges into the selection's char formats; without a selection, merges
    # into the typing format.
    def merge_char_format(format : TextCharFormat) : Nil
      if selection?
        @document.apply_char_format(selection_start, selection_end, format, merge: true)
      else
        @pending_format = char_format.merge(format)
      end
    end

    # A block keeps its table whatever *format* says (Qt keeps a block in its
    # table frame): a table block takes *format* with its own table reference,
    # so setting a format on a row cannot tear the table.
    def set_block_format(format : TextBlockFormat) : Nil
      from, to = selection_start, selection_end
      bs = @document.blocks
      b1 = @document.block_at(from).index
      b2 = @document.block_at(to).index
      if format.table_format || (b1..b2).none? { |i| bs[i].block_format.table_format }
        return @document.apply_block_format(from, to, format)
      end
      @document.edit do
        (b1..b2).each do |i|
          pos = @document.block_position(i)
          @document.apply_block_format(pos, pos, format.with_table_format(bs[i].block_format.table_format))
        end
      end
    end

    # `=`-setter spelling of `#set_block_format`.
    def block_format=(format : TextBlockFormat) : Nil
      set_block_format(format)
    end

    def merge_block_format(format : TextBlockFormat) : Nil
      @document.apply_block_format(selection_start, selection_end, format, merge: true)
    end

    # === Lists (Qt `createList`/`insertList`/`currentList`) ===

    # Makes the selected blocks (or the current block) items of a new list
    # sharing *format* (undoable). Membership in a previous list is replaced —
    # `merge` overrides `list_format` when the patch specifies one.
    def create_list(format : TextListFormat = TextListFormat.new) : TextList
      merge_block_format(TextBlockFormat.new(list_format: format))
      TextList.new(@document, format)
    end

    # :ditto:
    def create_list(style : TextListFormat::Style) : TextList
      create_list(TextListFormat.new(style: style))
    end

    # Inserts a new block and makes it the first item of a new list (one undo
    # step).
    def insert_list(format : TextListFormat = TextListFormat.new) : TextList
      @document.edit do
        insert_block
        create_list(format)
      end
    end

    # :ditto:
    def insert_list(style : TextListFormat::Style) : TextList
      insert_list(TextListFormat.new(style: style))
    end

    # The list the current block belongs to, as a fresh view — or nil.
    def current_list : TextList?
      block.block_format.list_format.try { |lf| TextList.new(@document, lf) }
    end

    # === Frames (Qt `insertFrame`/`currentFrame`) ===

    # Nests the selected blocks (or the current block) in a new child frame
    # under the frame at the selection start (undoable). Deviation from Qt's
    # `insertFrame` (which splits at the cursor): whole blocks join the frame
    # — a frame boundary is a row boundary on a cell grid.
    def insert_frame(format : TextFrameFormat = TextFrameFormat.new) : TextFrame
      base_block = @document.blocks[@document.block_at(selection_start).index]
      path = (base_block.block_format.frame_formats || [] of TextFrameFormat) + [format]
      merge_block_format(TextBlockFormat.new(frame_formats: path))
      TextFrame.new(@document, format, child: true)
    end

    # The innermost frame containing the cursor (Qt `currentFrame`); the
    # root frame when the block is not framed.
    def current_frame : TextFrame
      @document.frame_at(@position)
    end

    # === Undo grouping (delegates to the document) ===

    def begin_edit_block : Nil
      @document.begin_edit_block
    end

    def end_edit_block : Nil
      @document.end_edit_block
    end

    # Block form of `#begin_edit_block`/`#end_edit_block`: yields the cursor
    # and returns the block's value, closing the undo macro on every exit path
    # (see `TextDocument#edit`).
    #
    # ```
    # cursor.edit do |c|
    #   c.remove_selected_text
    #   c.insert_text "replacement"
    # end
    # ```
    def edit(& : self -> U) : U forall U
      begin_edit_block
      begin
        yield self
      ensure
        end_edit_block
      end
    end

    # === Document-edit adjustment ===

    # Shifts position and anchor for an edit of `removed` -> `added` chars at
    # `pos`. Insertions push positions at the insertion point forward (that's
    # how the editing cursor itself advances) — but not the position of a
    # cursor that `#keep_position_on_insert?`; positions inside a removed
    # range collapse to its start.
    protected def adjust(pos : Int32, removed : Int32, added : Int32) : Nil
      unless @keep_position_on_insert && removed == 0 && @position == pos
        @position = TextDocument.shift_position(@position, pos, removed, added)
      end
      @anchor = TextDocument.shift_position(@anchor, pos, removed, added)
    end

    # Moves both ends where *map* sends them (a table's re-rendering,
    # `TextDocument#text_width`).
    protected def remap(map : Proc(Int32, Int32)) : Nil
      @position = map.call(@position)
      @anchor = map.call(@anchor)
    end

    protected def rewind_to_start : Nil
      @position = @anchor = 0
      @pending_format = nil
    end

    # === Movement internals ===

    # One application of `op` from `from`; nil when no movement is possible.
    private def one_move(from : Int32, op : MoveOperation) : Int32?
      doc = @document
      case op
      when .no_move?
        from
      when .start?
        from == 0 ? nil : 0
      when .end?
        from == doc.size ? nil : doc.size
      when .left?, .previous_character?
        from > 0 ? from - 1 : nil
      when .right?, .next_character?
        from < doc.size ? from + 1 : nil
      when .word_left?, .previous_word?
        t = word_left_from(from)
        t == from ? nil : t
      when .word_right?, .next_word?
        t = word_right_from(from)
        t == from ? nil : t
      when .start_of_word?
        t = word_bounds_at(from)[0]
        t == from ? nil : t
      when .end_of_word?
        t = word_bounds_at(from)[1]
        t == from ? nil : t
      when .start_of_line?, .start_of_block?
        bp = doc.block_position(doc.block_at(from).index)
        from == bp ? nil : bp
      when .end_of_line?, .end_of_block?
        bi = doc.block_at(from).index
        be = doc.block_position(bi) + doc.blocks[bi].size
        from == be ? nil : be
      when .previous_block?
        bi = doc.block_at(from).index
        bi > 0 ? doc.block_position(bi - 1) : nil
      when .next_block?
        bi = doc.block_at(from).index
        bi < doc.block_count - 1 ? doc.block_position(bi + 1) : nil
      when .up?
        vertical_move(from, -1)
      when .down?
        vertical_move(from, 1)
      when .next_cell?, .previous_cell?, .next_row?, .previous_row?
        table_move(from, op)
      else
        raise "unreachable: unhandled MoveOperation #{op}"
      end
    end

    # `Up`/`Down` by one block in *dir*, preserving the block-local column.
    # Table structure is transparent: border rows are skipped, and a landing
    # on a data row is clamped into the cell under the column (never onto a
    # border glyph or its padding).
    private def vertical_move(from : Int32, dir : Int32) : Int32?
      doc = @document
      loc = doc.block_at(from)
      col = loc.offset
      target = loc.index + dir
      while (b = doc.blocks[target]?) && b.block_format.table_format && !TextTable.data_row?(b.text)
        target += dir
      end
      return if target < 0 || target >= doc.block_count
      pos = doc.block_position(target) + Math.min(col, doc.blocks[target].size)
      snap_into_cell(pos, target)
    end

    # Clamps *pos* into the text range of the table cell under it when block
    # *bi* is a table data row; *pos* unchanged otherwise.
    private def snap_into_cell(pos : Int32, bi : Int32) : Int32
      tf = @document.blocks[bi].block_format.table_format || return pos
      tbl = TextTable.new(@document, tf)
      cell = tbl.cell_at(pos) || return pos
      offset = tbl.cell_offset(*cell, pos) || return pos
      tbl.cell_position(*cell, offset) || pos
    end

    # One table move (`NextCell`/`PreviousCell`/`NextRow`/`PreviousRow`) from
    # *from*: nil unless *from* sits in a data cell and the adjacent cell/row
    # exists; otherwise the start of the target cell's text.
    private def table_move(from : Int32, op : MoveOperation) : Int32?
      loc = @document.block_at(from)
      tf = @document.blocks[loc.index].block_format.table_format || return
      tbl = TextTable.new(@document, tf)
      cell = tbl.cell_at(from) || return
      row, col = cell
      target =
        case op
        when .next_cell?     then tbl.next_cell(row, col)
        when .previous_cell? then tbl.previous_cell(row, col)
        when .next_row?      then {row + 1, col} if row + 1 < tbl.rows
        else                      {row - 1, col} if row > 0
        end
      target.try { |t| tbl.cell_position(*t, 0) }
    end

    # Start of the current/previous word: skip separators left, then word
    # chars. Block separators read as `'\n'` and count as non-word, so the
    # scan crosses them.
    #
    # Driven by `TextDocument#each_char_backward` rather than a per-position
    # `char_at`, so the whole scan costs one block lookup instead of one per
    # character (see the primitive's doc).
    private def word_left_from(from : Int32) : Int32
      p = from
      in_sep = true
      @document.each_char_backward(from) do |c|
        w = TextDocument.word_char?(c)
        in_sep = false if w
        # Separator phase, then word phase; the first separator seen after a
        # word char ends the scan.
        if in_sep || w
          p -= 1
          true
        else
          false
        end
      end
      p
    end

    # Start of the next word: skip the rest of the current word, then
    # separators (Qt `WordRight`). Deliberately *word-run then separator-run* —
    # the opposite phase order from the separators-first scan helpers, so it
    # cannot reuse them without moving where the caret lands.
    private def word_right_from(from : Int32) : Int32
      p = from
      in_word = true
      @document.each_char_forward(from) do |c|
        w = TextDocument.word_char?(c)
        in_word = false unless w
        if in_word || !w
          p += 1
          true
        else
          false
        end
      end
      p
    end

    # {start, end} of the word around `pos`; the preceding word in the same
    # block when between words. Collapses to {pos, pos} with no word before
    # `pos` in its block — Qt's word moves work within a block's layout, so
    # `WordUnderCursor` on an empty line, or before a line's first word,
    # selects nothing rather than a word lines above.
    private def word_bounds_at(pos : Int32) : {Int32, Int32}
      s = pos
      @document.each_char_backward(pos) do |c|
        TextDocument.word_char?(c) ? (s -= 1; true) : false
      end
      e = pos
      @document.each_char_forward(pos) do |c|
        TextDocument.word_char?(c) ? (e += 1; true) : false
      end
      if s == e
        # Not inside a word: take the word ending at or before pos.
        prev = word_left_from(pos)
        start = @document.block_position(@document.block_at(pos).index)
        if prev != pos && prev >= start
          # Only a word: at the document start the scan stops on separators.
          bounds = word_bounds_at(prev)
          return bounds unless bounds[0] == bounds[1]
        end
      end
      {s, e}
    end

    private def word_bounds : {Int32, Int32}
      word_bounds_at(@position)
    end
  end
end
