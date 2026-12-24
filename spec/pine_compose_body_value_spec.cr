require "./spec_helper"

include Crysterm

# `Widget::Pine::Compose#values` gives the message body as typed, not as it is
# displayed (tabs expanded, the last repaint's text).
describe "Widget::Pine::Compose#values" do
  it "gives the body's text, its tabs kept and its last edit in it" do
    s = headless_screen(60, 20)
    c = Widget::Pine::Compose.new parent: s, width: 60, height: 20
    c.body.value = "a\tb"
    c.values["body"].should eq "a\tb"
    s.repaint
    c.body.cursor_pos = 3
    c.body.insert_text "c"
    c.values["body"].should eq "a\tbc"
  end
end
