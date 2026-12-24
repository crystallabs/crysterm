require "./spec_helper"

describe "Table cell access" do
  it "treats negative indices as out of range" do
    s = headless_screen(40, 10)
    table = Crysterm::Widget::Table.new parent: s, rows: [["a", "b"], ["c", "d"]]
    table[-1, 0].should be_nil
    table[0, -1].should be_nil

    table[-1, 0] = "x"
    table[0, -1] = "x"
    table.rows.should eq [["a", "b"], ["c", "d"]]
  ensure
    s.try &.destroy
  end
end
