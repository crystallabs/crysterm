require "./spec_helper"

include Crysterm

# `ButtonGroup` membership follows Qt's `QButtonGroup`: a button is in one
# group at a time.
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
end
