require "./spec_helper"

include Crysterm

# The window's light, glyph tier and padding are read by every widget's paint
# but mark none of them dirty, so the damage engine must notice them change.

private def scene_window
  Window.new(input: IO::Memory.new, output: IO::Memory.new, error: IO::Memory.new,
    width: 30, height: 12, default_quit_keys: false,
    optimization: OptimizationFlag::DamageTracking)
end

# Paints until frames are selective.
private def settle(w)
  3.times { w.repaint }
  w.damage_fast_frames.should be > 0
end

describe "a scene-wide setting changed after the first frames" do
  it "re-places shadows when the light moves" do
    w = scene_window
    Widget::Box.new parent: w, top: 0, left: 0, width: 30, height: 12, style: Style.new(bg: 0x0055aa)
    style = Style.new bg: 0x202020
    style.shadow = true
    Widget::Box.new parent: w, top: 4, left: 10, width: 6, height: 3, style: style
    settle w
    w.light = :se
    w.repaint
    cell_bg(w, 9, 5).should_not eq 0x0055aa
    cell_bg(w, 16, 5).should eq 0x0055aa
  end

  it "redraws chrome in the new glyph tier" do
    w = scene_window
    Widget::Box.new parent: w, top: 2, left: 3, width: 8, height: 4, style: Style.new(border: true)
    settle w
    w.cell_rows[2][3].char.should eq '┌'
    w.glyph_tier = :ascii
    w.repaint
    w.cell_rows[2][3].char.should eq '+'

    # Set on the device, the way a sibling window's change arrives.
    w.repaint
    w.screen.glyph_tier = :unicode
    w.repaint
    w.cell_rows[2][3].char.should eq '┌'
  end

  it "moves the children when the window padding changes" do
    w = scene_window
    Widget::Box.new parent: w, top: 0, left: 0, width: 6, height: 1, content: "abc"
    settle w
    w.padding = Padding.new 2
    w.repaint
    w.cell_rows[0][0].char.should eq ' '
    w.cell_rows[2][2].char.should eq 'a'

    w.repaint
    w.padding.left = 4
    w.repaint
    w.cell_rows[2][2].char.should eq ' '
    w.cell_rows[2][4].char.should eq 'a'
  end
end
