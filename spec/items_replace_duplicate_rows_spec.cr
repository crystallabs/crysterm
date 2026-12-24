require "./spec_helper"

# Replacing the rows of an item view whose texts repeat: the cursor stays on its
# own row instead of jumping to the first row that reads the same.
describe "replacing rows with repeated texts" do
  it "keeps a List cursor on its row and announces no other one" do
    s = headless_screen(40, 12)
    list = Crysterm::Widget::List.new parent: s, width: 20, height: 5, items: %w[a b a c]
    s.repaint
    list.current_index = 2
    seen = [] of Int32
    list.on(Crysterm::Event::ItemSelected) { |e| seen << e.index }

    list.items = %w[a b a c d]
    list.current_index.should eq 2
    seen.should eq [2]
  ensure
    s.try &.destroy
  end

  it "still follows a text that moved to another row" do
    s = headless_screen(40, 12)
    list = Crysterm::Widget::List.new parent: s, width: 20, height: 5, items: %w[a b c]
    s.repaint
    list.current_index = 1
    list.items = %w[x a b c]
    list.current_index.should eq 2
  ensure
    s.try &.destroy
  end

  it "keeps a ListTable cursor on its row when rows are appended" do
    s = headless_screen(40, 12)
    rows = [["Name"], ["dup"], ["one"], ["dup"]]
    table = Crysterm::Widget::ListTable.new parent: s, top: 0, left: 0, height: 8, rows: rows
    s.repaint
    table.current_index = 3
    seen = [] of Int32
    table.on(Crysterm::Event::ItemSelected) { |e| seen << e.index }

    table.rows = rows + [["two"]]
    table.current_index.should eq 3
    seen.uniq.should eq [3]
  ensure
    s.try &.destroy
  end
end
