require "./spec_helper"

include Crysterm

# `ButtonGroup` membership follows Qt's `QButtonGroup`: a button is in one
# group at a time, an exclusive group has at most one checked member whatever
# state its members joined in, and a destroyed button leaves its group.
describe Crysterm::ButtonGroup do
  it "takes a button out of the group it was in" do
    s = headless_screen(40, 6)
    a = Widget::CheckBox.new parent: s
    b = Widget::CheckBox.new parent: s
    first = ButtonGroup.new
    second = ButtonGroup.new
    first.add_button a, 1
    first.add_button b, 2
    b.check

    second.add_button a, 7
    first.buttons.size.should eq 1
    first.id(a).should eq -1
    second.id(a).should eq 7
    a.group.same?(second).should be_true

    # The groups are independent: checking one's member leaves the other's.
    a.check
    b.checked?.should be_true
  end

  it "makes a checked button joining an exclusive group its selection" do
    s = headless_screen(40, 6)
    a = Widget::CheckBox.new parent: s, checked: true
    b = Widget::CheckBox.new parent: s, checked: true
    group = ButtonGroup.new
    clicks = 0
    group.on(Event::ButtonClick) { clicks += 1 }
    group.add_button a
    a.checked?.should be_true
    group.add_button b
    a.checked?.should be_false
    b.checked?.should be_true
    clicks.should eq 0
  end

  it "leaves the checks alone when a checked button joins a non-exclusive group" do
    s = headless_screen(40, 6)
    a = Widget::CheckBox.new parent: s, checked: true
    b = Widget::CheckBox.new parent: s, checked: true
    group = ButtonGroup.new exclusive: false
    group.add_button a
    group.add_button b
    a.checked?.should be_true
    b.checked?.should be_true
  end

  it "drops a destroyed member" do
    s = headless_screen(40, 6)
    a = Widget::CheckBox.new parent: s
    b = Widget::CheckBox.new parent: s
    group = ButtonGroup.new
    group.add_button a, 1
    group.add_button b, 2
    a.check
    a.destroy
    group.buttons.size.should eq 1
    group.checked_id.should eq -1
  end
end
