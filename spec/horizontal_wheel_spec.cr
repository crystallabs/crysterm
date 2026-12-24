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

  it "steps a slider, a scroll bar and a dial: right up, left down" do
    s = headless_screen(80, 24)
    slider = Widget::Slider.new parent: s, top: 0, left: 0, width: 20, height: 3, value: 50
    s.repaint
    2.times { hw_wheel s, ::Tput::Mouse::Action::WheelRight }
    hw_wheel s, ::Tput::Mouse::Action::WheelLeft
    slider.value.should eq 51
    slider.destroy

    bar = Widget::ScrollBar.new parent: s, top: 0, left: 0, width: 20, height: 3, value: 50
    s.repaint
    2.times { hw_wheel s, ::Tput::Mouse::Action::WheelRight }
    hw_wheel s, ::Tput::Mouse::Action::WheelLeft
    bar.value.should eq 51
    bar.destroy

    dial = Widget::Dial.new parent: s, top: 0, left: 0, width: 20, height: 3, value: 50
    s.repaint
    2.times { hw_wheel s, ::Tput::Mouse::Action::WheelRight }
    hw_wheel s, ::Tput::Mouse::Action::WheelLeft
    dial.value.should eq 51
  end

  it "steps through the tabs of a tab bar" do
    s = headless_screen(80, 24)
    tabs = Widget::TabWidget.new parent: s, top: 0, left: 0, width: 40, height: 8
    3.times { |i| tabs.add_tab "Tab #{i}", Widget::Box.new }
    s.repaint
    bar = tabs.@tab_bar.not_nil!
    at = ->(action : ::Tput::Mouse::Action) do
      s.dispatch_mouse ::Tput::Mouse::Event.new(action, ::Tput::Mouse::Button::None, bar.aleft + 1, bar.atop, source: :test)
    end
    at.call ::Tput::Mouse::Action::WheelRight
    tabs.current_index.should eq 1
    at.call ::Tput::Mouse::Action::WheelLeft
    tabs.current_index.should eq 0
  end

  it "dismisses a splash screen" do
    s = headless_screen(80, 24)
    sp = Widget::SplashScreen.new parent: s, top: 0, left: 0, width: 30, height: 8
    s.repaint
    hw_wheel s, ::Tput::Mouse::Action::WheelLeft
    s.children.includes?(sp).should be_false
  end
end
