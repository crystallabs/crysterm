require "./spec_helper"

include Crysterm

# Form navigation skips a field whose container is hidden (a tab page that is
# not current), as it skips a hidden field.
describe "Form navigation past a hidden container" do
  it "moves on to the next field on screen" do
    s = headless_screen(80, 24)
    form = Widget::Form.new parent: s, keys: true, vi_keys: true, width: 40, height: 10
    a = Widget::Button.new parent: form, content: "a", height: 1
    page = Widget::Box.new parent: form, top: 2, height: 3
    inner = Widget::Button.new parent: page, content: "b", height: 1
    c = Widget::Button.new parent: form, top: 6, content: "c", height: 1
    page.hide
    a.focus
    s.emit Crysterm::Event::KeyPress, kp('j')
    c.focused?.should be_true
    s.emit Crysterm::Event::KeyPress, kp('k')
    a.focused?.should be_true
    page.show
    s.emit Crysterm::Event::KeyPress, kp('j')
    inner.focused?.should be_true
  end
end
