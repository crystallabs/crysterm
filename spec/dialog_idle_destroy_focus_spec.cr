require "./spec_helper"

include Crysterm

private def open_input(s)
  Widget::Button.new(parent: s, content: "x", height: 1).focus
  dlg = Widget::InputDialog.new parent: s, width: 30, height: 8
  dlg.open("Name?") { }
  dlg.line_edit.focused?.should be_true
  dlg
end

# The window has one saved-focus slot: a dialog that is not open must leave it,
# and the focus, to the dialog that is.
describe "Destroying an idle dialog under an open one" do
  it "leaves the focus alone (MessageBox)" do
    s = headless_screen(80, 30)
    idle = Widget::MessageBox.new parent: s, width: 20, height: 6
    dlg = open_input s
    idle.destroy
    dlg.line_edit.focused?.should be_true
  end

  it "leaves the focus alone (ColorDialog)" do
    s = headless_screen(80, 30)
    idle = Widget::ColorDialog.new parent: s, width: 56, height: 20
    dlg = open_input s
    idle.destroy
    dlg.line_edit.focused?.should be_true
  end

  it "still restores the focus when the destroyed dialog is the open one" do
    s = headless_screen(80, 30)
    button = Widget::Button.new parent: s, content: "x", height: 1
    button.focus
    box = Widget::MessageBox.new parent: s, width: 20, height: 6
    box.open("Sure?") { |_| }
    button.focused?.should be_false
    box.destroy
    button.focused?.should be_true
    color = Widget::ColorDialog.new parent: s, width: 56, height: 20
    color.open { |_| }
    button.focused?.should be_false
    color.destroy
    button.focused?.should be_true
  end
end
