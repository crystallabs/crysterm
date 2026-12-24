require "./spec_helper"

include Crysterm

# A clicked command is the current one afterwards, also when its callback
# moved it by removing another.
describe "ActionBar command that edits its bar" do
  it "selects itself at its new index" do
    s = headless_screen(80, 24)
    bar = Widget::CommandBar.new parent: s, width: 60, height: 1, keys: true, mouse: true
    bar.auto_prefix = false
    bar.add_item("a") { }
    bar.add_item("b") { bar.remove_item 0; nil }
    bar.add_item("c") { }
    s.repaint
    box = bar.item_boxes[1]
    click s, box.aleft + 1, box.atop
    bar.items.should eq ["b", "c"]
    bar.items[bar.current_index].should eq "b"
  end
end
