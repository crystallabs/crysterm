require "./spec_helper"

include Crysterm

# The text of a `Widget::LineEdit` that masks it stays in the field: neither a
# copy, a cut nor a kill takes it out, as Qt's `QLineEdit` copies only in the
# `Normal` echo mode.

private def field(mode : Widget::LineEdit::EchoMode)
  s = headless_screen(40, 3)
  te = Widget::LineEdit.new parent: s, left: 0, top: 0, width: 20, height: 1, content: "secret", echo_mode: mode
  te.kill_ring = KillRing.new
  clipboard = (s.application || Crysterm::Application.global).clipboard
  clipboard.text = "old"
  s.repaint
  {te, clipboard}
end

private def press(te, key : Tput::Key)
  te._listener kp('\0', key)
end

describe "Widget::LineEdit masked text" do
  {% for mode in %w[Password NoEcho PasswordEchoOnEdit] %}
    it "is neither copied, cut nor killed into the kill ring in {{ mode.id }}" do
      te, clipboard = field Widget::LineEdit::EchoMode::{{ mode.id }}
      te.select_all
      te.copy.should be_false
      press te, Tput::Key::CtrlC
      te.cut.should be_false
      press te, Tput::Key::CtrlX
      clipboard.text.should eq "old"
      te.value.should eq "secret"
      te.clear_selection
      te.cursor_pos = 6
      press te, Tput::Key::CtrlU
      te.value.should eq ""
      te.kill_ring.yank.should be_nil
    end
  {% end %}

  it "is copied and killed in Normal" do
    te, clipboard = field Widget::LineEdit::EchoMode::Normal
    te.select_all
    press te, Tput::Key::CtrlC
    clipboard.text.should eq "secret"
    te.clear_selection
    te.cursor_pos = 6
    press te, Tput::Key::CtrlU
    te.kill_ring.yank.should eq "secret"
  end
end
