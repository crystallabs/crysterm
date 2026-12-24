require "./spec_helper"

include Crysterm

# A click on either cell of a wide character is a click on that character: a
# `Widget::TextBrowser` link of wide text activates over exactly its own cells.
describe "Widget::TextBrowser links of wide text" do
  it "activate on both cells of their characters and on no neighbour's" do
    s = headless_screen(40, 5)
    tb = Widget::TextBrowser.new parent: s, left: 0, top: 0, width: 40, height: 5
    tb.set_markdown "漢[中文](x)後"
    s.repaint
    hits = [] of Int32
    x = 0
    tb.on(Event::AnchorClick) { hits << x }
    10.times do |i|
      x = i
      click s, i, 0
    end
    hits.should eq [2, 3, 4, 5]
  end
end
