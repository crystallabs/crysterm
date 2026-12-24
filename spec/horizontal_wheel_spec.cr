require "./spec_helper"

include Crysterm

# A horizontal wheel (`Tput::Mouse::Action::WheelLeft`/`WheelRight`: a tilted
# wheel or a sideways touchpad gesture) scrolls sideways, like Shift+wheel.

private def hw_wheel(s, action, shift = false)
  s.dispatch_mouse ::Tput::Mouse::Event.new(action, ::Tput::Mouse::Button::None, 2, 1, shift: shift, source: :test)
end

# A 10x4 viewport over 20 columns and 12 lines, so both axes can scroll.
private def hw_box(s)
  Widget::ScrollableBox.new parent: s, top: 0, left: 0, width: 10, height: 4,
    wrap_content: false,
    content: Array.new(12) { "ABCDEFGHIJKLMNOPQRST" }.join('\n')
end

describe "horizontal wheel" do
  it "scrolls the widget sideways and leaves the vertical position alone" do
    s = headless_screen(80, 24)
    box = hw_box s
    s.repaint
    top = box.child_base

    2.times { hw_wheel s, ::Tput::Mouse::Action::WheelRight }
    box.child_base_x.should eq 2
    hw_wheel s, ::Tput::Mouse::Action::WheelLeft
    box.child_base_x.should eq 1
    box.child_base.should eq top
  end

  it "does the same as Shift+wheel" do
    s = headless_screen(80, 24)
    box = hw_box s
    s.repaint
    hw_wheel s, ::Tput::Mouse::Action::WheelDown, shift: true
    box.child_base_x.should eq 1
  end

  it "over a disabled widget scrolls its scrollable ancestor sideways" do
    s = headless_screen(80, 24)
    box = hw_box s
    child = Widget::Box.new parent: box, top: 0, left: 0, width: 5, height: 3
    child.on(Crysterm::Event::Mouse) { }
    child.state = :disabled
    s.repaint
    hw_wheel s, ::Tput::Mouse::Action::WheelRight
    box.child_base_x.should eq 1
  end
end
