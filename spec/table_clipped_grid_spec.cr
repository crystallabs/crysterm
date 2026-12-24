require "./spec_helper"

# A table partly hidden by a scrolled container shows the same cells as the whole
# table does, just fewer of them: grid lines stay at their place in the table
# rather than at the edge of what is visible.
private GRID_ROWS = [["name", "val"], ["aaaa", "111"], ["bbbb", "222"], ["cccc", "333"]]

private def grid_table(kind, parent) : Crysterm::Widget
  style = Crysterm::Style.new border: true
  case kind
  when :table
    Crysterm::Widget::Table.new parent: parent, top: 0, left: 0, rows: GRID_ROWS, style: style
  else
    Crysterm::Widget::ListTable.new parent: parent, top: 0, left: 0, height: 9, rows: GRID_ROWS, style: style
  end
end

private def screen_with(css)
  s = headless_screen 40, 14
  s.stylesheet = css if css
  s
end

# Text and background of a *w* x *h* area at the origin.
private def area(s, w, h)
  Array.new(h) { |y| {row_text(s, y, 0...w), Array.new(w) { |x| cell_bg s, x, y }} }
end

private def whole(kind, css = nil)
  s = screen_with css
  grid_table kind, s
  s.repaint
  area s, 24, 10
ensure
  s.try &.destroy
end

describe "table grid under a clipping container" do
  {:table, :list_table}.each do |kind|
    {nil, "Cell { background-color: #102030; }"}.each do |css|
      it "scrolls the lines of a #{kind} along with its text#{" and cell colors" if css}" do
        full = whole kind, css
        s = screen_with css
        box = Crysterm::Widget::Box.new parent: s, top: 0, left: 0, width: 24, height: 5, scrollable: true
        grid_table kind, box
        s.repaint
        area(s, 24, 5).should eq full[0, 5]
        (1..4).each do |offset|
          box.scroll 1, always: true
          s.repaint
          box.child_base.should eq offset
          area(s, 24, 5).should eq full[offset, 5]
        end
      ensure
        s.try &.destroy
      end

      it "crops a #{kind} hanging off the top left of the screen#{" with cell colors" if css}" do
        full = whole kind, css
        s = screen_with css
        table = grid_table kind, s
        table.top = -2
        table.left = -4
        s.repaint
        shown = full[2..].map { |text, bgs| {text[4..], bgs[4..]} }
        area(s, 20, 8).should eq shown
        row_text(s, 13).strip.should eq ""
        (0...14).all? { |y| cell_bg(s, 39, y) == cell_bg(s, 39, 13) }.should be_true
      ensure
        s.try &.destroy
      end
    end
  end
end
