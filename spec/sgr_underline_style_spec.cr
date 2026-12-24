require "./spec_helper"

include Crysterm

private def underlined?(params : String, from : Int64 = Window::DEFAULT_ATTR) : Bool
  attr = SGR.params_to_attr params, from, Window::DEFAULT_ATTR
  (Attr.flags(attr) & Attr::UNDERLINE) != 0
end

# `4:n` selects an underline style; every style shows as the one underline
# there is, and style 0 is no underline.
describe "SGR underline styles" do
  it "turns the underline on for a style and off for style 0" do
    on = SGR.params_to_attr "4:3", Window::DEFAULT_ATTR, Window::DEFAULT_ATTR
    underlined?("4:3").should be_true
    underlined?("4").should be_true
    underlined?("4:0", on).should be_false
  end

  it "applies the parameters after `4:0`" do
    attr = SGR.params_to_attr "4;1;4:0;31", Window::DEFAULT_ATTR, Window::DEFAULT_ATTR
    Attr.flags(attr).should eq Attr::BOLD
    Attr.unpack_color(Attr.fg(attr)).should eq Colors.palette_to_rgb(1)
  end

  it "ends an underline a program in a terminal turns off with `4:0`" do
    em = emu
    em.feed "\e[4:3mab\e[4:0mcd"
    flags = em.lines[0].map { |c| Attr.flags(c.attr) & Attr::UNDERLINE != 0 }
    flags[0, 4].should eq [true, true, false, false]
  end
end
