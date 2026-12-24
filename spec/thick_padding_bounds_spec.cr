require "./spec_helper"

include Crysterm

# Padding thicker than the box it is on fills the box and nothing beside it.

private BG = 0x334455

# The columns and rows the color BG was painted on.
private def painted(w)
  rows = [] of Int32
  columns = [] of Int32
  w.cell_rows.each_index do |y|
    w.cell_rows[y].size.times do |x|
      next unless cell_bg(w, x, y) == BG
      rows << y
      columns << x
    end
  end
  {columns.minmax, rows.minmax}
end

describe "padding thicker than its box" do
  it "stays inside a box shorter than it" do
    w = headless_screen 30, 14
    Widget::Box.new parent: w, top: 6, left: 5, width: 12, height: 2, style: Style.new(bg: BG, padding: 4)
    w.repaint
    painted(w).should eq({ {5, 16}, {6, 7} })
  end

  it "stays inside a box narrower than it" do
    w = headless_screen 30, 14
    Widget::Box.new parent: w, top: 1, left: 12, width: 2, height: 12, style: Style.new(bg: BG, padding: 4)
    w.repaint
    painted(w).should eq({ {12, 13}, {1, 12} })
  end

  it "stays inside the viewport a box is scrolled out of" do
    w = headless_screen 30, 14
    area = Widget::Box.new parent: w, top: 4, left: 5, width: 12, height: 6, scrollable: true
    Widget::Box.new parent: area, top: -1, left: 0, width: 8, height: 2,
      style: Style.new(bg: BG, border: true, padding: 1)
    w.repaint
    painted(w).should eq({ {5, 12}, {4, 4} })
  end
end
