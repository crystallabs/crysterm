require "./spec_helper"

include Crysterm

# A drop-down goes down with its owner: detached from the window while open,
# the owner takes the pop-up along, and opens it anew when back.
describe "Pop-up owner detached while open" do
  it "closes a ComboBox's list" do
    s = headless_screen(80, 24)
    combo = Widget::ComboBox.new ["a", "b"], parent: s, width: 10, height: 1
    s.repaint
    combo.show_popup
    list = combo.popup_widget.not_nil!
    list.visible?.should be_true
    s.remove combo
    list.visible?.should be_false
    combo.open?.should be_false
    s.popup_grab_active?.should be_false
    s.append combo
    s.repaint
    combo.toggle_popup
    combo.open?.should be_true
    s.popup_grab_active?.should be_true
  end

  it "closes a DateEdit's calendar" do
    s = headless_screen(80, 24)
    edit = Widget::DateEdit.new parent: s, width: 14, height: 1, calendar_popup: true
    s.repaint
    edit.show_popup
    edit.open?.should be_true
    calendar = edit.popup_widget.not_nil!
    s.remove edit
    calendar.visible?.should be_false
    edit.open?.should be_false
  end
end
