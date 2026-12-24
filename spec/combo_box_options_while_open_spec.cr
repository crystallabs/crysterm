require "./spec_helper"

include Crysterm

# Changing the options under an open drop-down keeps the highlighted option,
# which is the one Enter commits.
describe "ComboBox options changed while open" do
  it "commits the highlighted option, not the first" do
    s = headless_screen(80, 24)
    combo = Widget::ComboBox.new ["a", "b", "c"], parent: s, width: 10, height: 1, current_index: 2
    s.repaint
    combo.focus
    combo.show_popup
    combo.add_item "d"
    s.emit Crysterm::Event::KeyPress, kp(key: Tput::Key::Enter)
    combo.current_text.should eq "c"
  end

  it "keeps a highlight moved off the current option" do
    s = headless_screen(80, 24)
    combo = Widget::ComboBox.new ["a", "b", "c"], parent: s, width: 10, height: 1, current_index: 2
    s.repaint
    combo.focus
    combo.show_popup
    s.emit Crysterm::Event::KeyPress, kp(key: Tput::Key::Up)
    combo.insert_item 0, "z"
    s.emit Crysterm::Event::KeyPress, kp(key: Tput::Key::Enter)
    combo.current_text.should eq "b"
  end
end
