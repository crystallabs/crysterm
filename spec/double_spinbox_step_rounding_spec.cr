require "./spec_helper"

describe "DoubleSpinBox stepping" do
  it "reaches the displayed numbers exactly" do
    s = headless_screen(40, 10)
    box = Crysterm::Widget::DoubleSpinBox.new parent: s, value: 0.0, minimum: -1.0, maximum: 1.0, single_step: 0.1
    10.times { box.step_up }
    box.value.should eq 1.0
    10.times { box.step_down }
    box.value.should eq 0.0
    box.text.should eq "0.00"
  ensure
    s.try &.destroy
  end

  it "shows no negative zero" do
    s = headless_screen(40, 10)
    box = Crysterm::Widget::DoubleSpinBox.new parent: s, value: 0.3, minimum: -1.0, maximum: 1.0, single_step: 0.1
    3.times { box.step_down }
    box.text.should eq "0.00"
  ensure
    s.try &.destroy
  end

  it "keeps a step finer than the shown decimals" do
    s = headless_screen(40, 10)
    box = Crysterm::Widget::DoubleSpinBox.new parent: s, value: 0.0, single_step: 0.001
    box.step_up
    box.value.should eq 0.001
  ensure
    s.try &.destroy
  end
end
