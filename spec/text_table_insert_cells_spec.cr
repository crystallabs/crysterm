require "./spec_helper"

# `TextCursor#insert_table`'s cells read back as they were given.

describe "TextCursor#insert_table cells" do
  it "gives back a word the document's width breaks" do
    doc = Crysterm::TextDocument.new
    doc.text_width = 14
    table = doc.cursor.insert_table(["abcdefghijklmnopqrstuvwxyz"], [["x"]])
    table.cell_text(0, 0).should eq "abcdefghijklmnopqrstuvwxyz"
    doc.text_width = nil
    table.cell_text(0, 0).should eq "abcdefghijklmnopqrstuvwxyz"
    doc.undo.should be_true
    doc.to_plain_text.should eq ""
    doc.redo.should be_true
    table.cell_text(0, 0).should eq "abcdefghijklmnopqrstuvwxyz"
  end

  it "takes any line break in a cell for a space, the grid staying whole" do
    doc = Crysterm::TextDocument.new
    table = doc.cursor.insert_table(["a\r\nb", "c\rd"], [["e\u2029f", "g\nh"]])
    doc.block_count.should eq 5
    table.rows.should eq 2
    [{0, 0}, {0, 1}, {1, 0}, {1, 1}].map { |(r, c)| table.cell_text(r, c) }.should eq ["a b", "c d", "e f", "g h"]
    table.set_cell_text(1, 1, "i\r\nj")
    table.cell_text(1, 1).should eq "i j"
  end
end
