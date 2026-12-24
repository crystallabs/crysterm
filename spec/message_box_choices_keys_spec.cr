require "./spec_helper"

include Crysterm

# Left/Right in a `choices:` question step from the choice that has the focus,
# also when Tab moved it there.
describe "MessageBox choices" do
  it "steps from the focused choice after Tab" do
    s = headless_screen(80, 24)
    box = Widget::MessageBox.new parent: s, width: 40, height: 8
    picked = nil
    box.open("Which?", ["a", "b", "c"]) { |i| picked = i }
    s.emit Crysterm::Event::KeyPress, kp(key: Tput::Key::Tab)
    s.emit Crysterm::Event::KeyPress, kp(key: Tput::Key::Right)
    s.emit Crysterm::Event::KeyPress, kp(key: Tput::Key::Enter)
    picked.should eq 2
  end
end
