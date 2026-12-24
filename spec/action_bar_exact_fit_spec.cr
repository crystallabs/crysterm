require "./spec_helper"

include Crysterm

# The gap after the last item needs no room, so a bar its items exactly fill
# shows all of them and has nothing to scroll.
describe "ActionBar exact fit" do
  it "does not scroll when the last item ends at the bar's edge" do
    s = headless_screen(80, 24)
    # Three 5-cell items (text + 2) and two 2-cell gaps.
    bar = Widget::CommandBar.new parent: s, width: 19, height: 1, keys: true
    bar.auto_prefix = false
    3.times { |i| bar.add_item("ab#{i}") { } }
    s.repaint
    bar.current_index = 2
    bar.left_base.should eq 0
    bar.current_index.should eq 2
  end

  it "scrolls when the last item is a cell short of fitting" do
    s = headless_screen(80, 24)
    bar = Widget::CommandBar.new parent: s, width: 18, height: 1, keys: true
    bar.auto_prefix = false
    3.times { |i| bar.add_item("ab#{i}") { } }
    s.repaint
    bar.current_index = 2
    bar.left_base.should eq 2
  end
end
