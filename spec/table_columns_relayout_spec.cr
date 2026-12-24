require "./spec_helper"

# Column widths depend on the interior width and `column_spacing`, either of
# which can change after the row text was built. The text has to follow.
private RELAYOUT_ROWS = [["name", "val"], ["cccc", "123"]]

describe "table text after the column widths change" do
  it "keeps right-aligned cells whole when a stylesheet adds a border to a fixed-width ListTable" do
    s = headless_screen(40, 10)
    s.stylesheet = "ListTable { border: solid; }"
    Crysterm::Widget::ListTable.new parent: s, top: 0, left: 0, width: 24, height: 5,
      align: Tput::AlignFlag::Right, rows: RELAYOUT_ROWS
    s.repaint
    row_text(s, 1).should eq "│      name│       val │"
    row_text(s, 2).should eq "│      cccc│       123 │"
  ensure
    s.try &.destroy
  end

  it "keeps right-aligned cells whole when a stylesheet adds a border to a fixed-width Table" do
    s = headless_screen(40, 10)
    s.stylesheet = "Table { border: solid; }"
    Crysterm::Widget::Table.new parent: s, top: 0, left: 0, width: 24,
      align: Tput::AlignFlag::Right, rows: RELAYOUT_ROWS
    s.repaint
    row_text(s, 1).should eq "│      name│       val │"
    row_text(s, 3).should eq "│      cccc│       123 │"
  ensure
    s.try &.destroy
  end

  it "applies column_spacing to tables already on screen" do
    s = headless_screen(60, 10)
    table = Crysterm::Widget::Table.new parent: s, top: 0, left: 0, rows: RELAYOUT_ROWS,
      style: Crysterm::Style.new(border: true)
    list = Crysterm::Widget::ListTable.new parent: s, top: 0, left: 30, height: 5, rows: RELAYOUT_ROWS,
      style: Crysterm::Style.new(border: true)
    s.repaint
    table.column_spacing = 6
    list.column_spacing = 6
    s.repaint
    [table.awidth, list.awidth].should eq [23, 23]
    row_text(s, 1, 0..23).should eq "│   name   │   val    │ "
    row_text(s, 1, 30..53).should eq "│   name   │   val    │ "
    row_text(s, 2, 30..53).should eq "│   cccc   │   123    │ "
  ensure
    s.try &.destroy
  end
end
