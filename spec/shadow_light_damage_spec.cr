require "./spec_helper"

include Crysterm

# A shadow without explicit sides falls away from the light, and spills a cell
# past its ends under a `Spot` one. The damage engine and `#visible_region`
# must count the cells it really paints, not the resting right/bottom band.

private def lit_window(light, optimization = OptimizationFlag::DamageTracking)
  w = Window.new(input: IO::Memory.new, output: IO::Memory.new, error: IO::Memory.new,
    width: 40, height: 16, default_quit_keys: false, optimization: optimization)
  w.light = light
  w
end

private def shadowed_box(w, **geometry)
  style = Style.new bg: 0x202020
  style.shadow = true
  Widget::Box.new **geometry, parent: w, style: style
end

private BLUE = 0x0055aa

describe "shadow extents under the light in effect" do
  it "repaints what a shadow falling to the left covered when its box moves" do
    w = lit_window :se
    Widget::Box.new parent: w, top: 4, left: 8, width: 2, height: 4, style: Style.new(bg: BLUE)
    box = shadowed_box w, top: 5, left: 10, width: 4, height: 2
    w.repaint
    cell_bg(w, 9, 5).should_not eq BLUE

    box.left = 25
    w.repaint
    w.damage_fast_frames.should be > 0
    cell_bg(w, 9, 5).should eq BLUE
    cell_bg(w, 8, 4).should eq BLUE
  end

  it "repaints the cells a spot light's shadow spills over" do
    w = lit_window Light.new(Light::Direction::N, :spot)
    Widget::Box.new parent: w, top: 7, left: 9, width: 1, height: 4, style: Style.new(bg: BLUE)
    box = shadowed_box w, top: 5, left: 10, width: 4, height: 2
    w.repaint
    cell_bg(w, 9, 7).should_not eq BLUE

    box.left = 25
    w.repaint
    w.damage_fast_frames.should be > 0
    cell_bg(w, 9, 7).should eq BLUE
  end

  it "counts the side the shadow falls on as covered" do
    w = lit_window :se
    under = Widget::Box.new parent: w, top: 0, left: 0, width: 20, height: 10
    shadowed_box w, top: 5, left: 10, width: 4, height: 2
    w.repaint
    region = under.visible_region
    region.contains?(9, 5).should be_false
    region.contains?(14, 6).should be_true
  end
end
