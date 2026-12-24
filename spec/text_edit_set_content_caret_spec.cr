require "./spec_helper"

include Crysterm

# `Widget::TextEdit#set_content` / `#set_text` replace the document as
# `#set_tags` does, so they settle the view's caret as it does: back at the top,
# reported, with no format left over from typing in the old text.
describe "Widget::TextEdit#set_content" do
  it "rewinds the caret with its event and drops the typing format" do
    s = headless_screen(20, 3)
    te = Widget::TextEdit.new parent: s, left: 0, top: 0, width: 20, height: 3
    te.set_tags "old text"
    te.cursor_position = 4
    te.merge_current_char_format TextCharFormat.new(bold: true)
    carets = [] of Int32
    te.on(Event::CursorPositionChanged) { |e| carets << e.position }
    te.set_content "new"
    te.cursor_pos.should eq 0
    carets.should eq [0]
    te._listener kp('x')
    te.value.should eq "xnew"
    te.to_tags.should eq "xnew"
  end
end
