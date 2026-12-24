require "./spec_helper"

include Crysterm

private def flow_box(engine, height = 6, count = 16)
  s = headless_screen(80, 24)
  box = Widget::Box.new parent: s, top: 0, left: 0, width: 12, height: height,
    layout: engine, overflow: :ignore, scrollable: true
  count.times { Widget::Box.new parent: box, width: 3, height: 2 }
  {s, box}
end

private def positions(box)
  box.children.map { |c| {c.rleft, c.rtop} }
end

describe "Flow layouts in a scrolled container" do
  {Layout::Wrap, Layout::UniformGrid, Layout::Masonry}.each do |engine|
    it "#{engine} places the rows below the viewport, and none moves on scrolling" do
      s, box = flow_box engine.new
      expected = Array.new(16) { |i| {i % 4 * 3, i // 4 * 2} }
      s.repaint
      positions(box).should eq expected

      # Every offset, among them those that cut a row in half.
      [6, 7, 5, 0].each do |line|
        box.scroll_to line
        s.repaint
        positions(box).should eq expected
      end
    end
  end

  it "does not lay the next row over one taller than the container" do
    s, box = flow_box Layout::Wrap.new, height: 4, count: 0
    Widget::Box.new parent: box, width: 12, height: 10
    below = Widget::Box.new parent: box, width: 12, height: 2
    s.repaint
    below.rtop.should eq 10
  end

  it "does not move a child when its neighbour is nudged by its state" do
    without_default_theme do
      s, box = flow_box Layout::Wrap.new, count: 3
      s.stylesheet = "Box:hover { left: 1ch; }"
      s.repaint
      before = positions(box)
      box.children[0].state = :hovered
      s.repaint
      box.children[0].lpos.not_nil!.xi.should eq 1
      positions(box).should eq before
    end
  end
end
