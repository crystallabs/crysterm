require "./spec_helper"

include Crysterm

# A `Widget::TextEdit`'s table is pre-rendered text, edited cell by cell: no
# edit may cut into its rows, whether it comes from a key, from `#cut`,
# `#paste` or `#insert_text`, or from a caret outside the table whose selection
# reaches into it.

private TABLE = "| Name | N |\n| --- | ---: |\n| ab | 1 |\n| c | 22 |"

private def table_edit(md = TABLE)
  s = headless_screen(40, 12)
  te = Widget::TextEdit.new parent: s, left: 0, top: 0, width: 40, height: 12
  te.set_markdown md
  s.repaint
  format = te.document.blocks.compact_map(&.block_format.table_format).first
  {s, te, TextTable.new(te.document, format)}
end

private def cell_end(tbl, row, col)
  tbl.cell_text_range(row, col).not_nil!.end
end

private def clipboard_of(te)
  (te.window.application || Crysterm::Application.global).clipboard
end

describe "Widget::TextEdit table integrity" do
  it "cuts nothing from a selection touching a table" do
    _, te, tbl = table_edit
    before = te.value
    te.selection_anchor = 0
    te.cursor_pos = cell_end(tbl, 1, 0)
    te.cut.should be_false
    te.value.should eq before
  end

  it "pastes the clipboard's plain text into the caret's cell" do
    _, te, tbl = table_edit
    te.cursor_pos = cell_end(tbl, 1, 0)
    clipboard_of(te).text = "x\ny"
    te.paste
    tbl.cell_text(1, 0).should eq "abx y"
    te.value.lines.map(&.size).uniq!.size.should eq 1
  end

  it "absorbs an insert over a selection that reaches a table from outside" do
    _, te, tbl = table_edit "before\n\n#{TABLE}\n\nafter"
    before = te.value
    te.selection_anchor = cell_end(tbl, 1, 0)
    te.cursor_pos = te.document.size
    te.insert_text "Z"
    te.paste
    te.value.should eq before
  end

  it "deletes a whole grapheme cluster in a cell" do
    _, te, tbl = table_edit
    te.full_unicode?.should be_true
    tbl.set_cell_text(1, 0, "ae\u0301b")
    te.cursor_pos = cell_end(tbl, 1, 0) - 1
    te._listener kp('\0', Tput::Key::Backspace)
    tbl.cell_text(1, 0).should eq "ab"
    tbl.set_cell_text(1, 0, "e\u0301b")
    te.cursor_pos = tbl.cell_text_range(1, 0).not_nil!.begin
    te._listener kp('\0', Tput::Key::Delete)
    tbl.cell_text(1, 0).should eq "b"
  end
end
