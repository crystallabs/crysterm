require "./spec_helper"

private def sorted_column(cells, order : Crysterm::TableLayout::SortOrder = :ascending)
  s = headless_screen(40, 20)
  table = Crysterm::Widget::ListTable.new parent: s, height: 10, rows: [["v"]] + cells.map { |c| [c] }
  table.sort_by_column 0, order
  table.rows[1..].map(&.[0])
ensure
  s.try &.destroy
end

describe "ListTable sorting of a column mixing numbers and text" do
  it "keeps the numbers in order whatever order the rows arrive in" do
    ["10", "1a", "9", "11", "2"].each_permutation do |cells|
      sorted_column(cells).should eq ["2", "9", "10", "11", "1a"]
    end
  end

  it "is not derailed by a cell that parses as NaN" do
    sorted_column(["3", "nan", "1", "2"]).should eq ["1", "2", "3", "nan"]
  end

  it "puts empty cells first, or last when descending" do
    sorted_column(["2", "", "x", "1"]).should eq ["", "1", "2", "x"]
    sorted_column(["2", "", "x", "1"], :descending).should eq ["x", "2", "1", ""]
  end
end
