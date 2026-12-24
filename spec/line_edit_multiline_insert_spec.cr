require "./spec_helper"

include Crysterm

# A `Widget::LineEdit` holds one line: whatever brings text into it (a yank, the
# `Ctrl-V` key, `#paste`, `#insert_text`, a terminal's paste) has its line
# breaks turned into spaces before it reaches the buffer.

private def line_edit
  s = headless_screen(40, 3)
  te = Widget::LineEdit.new parent: s, left: 0, top: 0, width: 20, height: 1
  s.repaint
  {s, te}
end

private def clipboard_of(te)
  (te.window.application || Crysterm::Application.global).clipboard
end

describe "Widget::LineEdit multi-line inserts" do
  it "flattens the clipboard on Ctrl-V, in the value and in the event" do
    s, te = line_edit
    clipboard_of(te).text = "foo\r\nbar\n"
    changed = [] of String
    te.on(Event::TextChanged) { |e| changed << e.value }
    te._listener kp('\0', Tput::Key::CtrlV)
    te.value.should eq "foo bar"
    te.cursor_pos.should eq 7
    changed.should eq ["foo bar"]
    s.repaint
    te.value.should eq "foo bar"
  end

  it "flattens a yank and #insert_text" do
    _, te = line_edit
    te.kill_ring = KillRing.new
    te.kill_ring.kill "a\nb", prepend: false
    te._listener kp('\0', Tput::Key::CtrlY)
    te.value.should eq "a b"
    te.insert_text "\nc\rd"
    te.value.should eq "a b c d"
    te.cursor_pos.should eq 7
  end

  it "measures a CRLF text for a multi-line editor's caret as it goes in" do
    s = headless_screen(40, 5)
    te = Widget::PlainTextEdit.new parent: s, left: 0, top: 0, width: 20, height: 4
    te.value = "zz"
    te.cursor_pos = 0
    te.insert_text "a\r\nb"
    te.value.should eq "a\nbzz"
    te.cursor_pos.should eq 3
  end
end
