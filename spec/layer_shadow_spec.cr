require "./spec_helper"

include Crysterm

# A layer (a widget with a `z_index`) casts its shadow and tint on the content
# beneath it, exactly as it does painted in line: the shadow band covers cells
# its plane holds nothing for, and must darken what is there, not erase it.

private def shade_window(optimization = OptimizationFlag::None)
  w = Window.new(input: IO::Memory.new, output: IO::Memory.new, error: IO::Memory.new,
    width: 20, height: 8, default_quit_keys: false, optimization: optimization)
  Widget::Box.new parent: w, top: 0, left: 0, width: 20, height: 8,
    content: Array.new(8) { "x" * 20 }.join('\n'), style: Style.new(fg: 0xffffff, bg: 0x0055aa)
  w
end

private def cells(w)
  w.cell_rows.map { |row| row.map { |c| {c.attr, c.char} } }
end

private def frame_of(z : Int32?, optimization = OptimizationFlag::None, &)
  w = shade_window optimization
  style = Style.new bg: 0x202020
  style.z_index = z
  yield style
  box = Widget::Box.new parent: w, top: 2, left: 5, width: 6, height: 3, style: style
  w.repaint
  {w, box}
end

describe "a layer's shadow" do
  it "darkens the content beneath it" do
    flat, _ = frame_of(nil, &.shadow=(true))
    layer, _ = frame_of(5, &.shadow=(true))
    layer.cell_rows[3][11].char.should eq 'x'
    cell_bg(layer, 11, 3).should eq cell_bg(flat, 11, 3)
    cells(layer).should eq cells(flat)
  end

  it "draws a thin shadow's glyphs over the content's own background" do
    flat, _ = frame_of(nil, &.shadow=(Shadow.new(ratio: :half)))
    layer, _ = frame_of(5, &.shadow=(Shadow.new(ratio: :half)))
    cells(layer).should eq cells(flat)
  end

  it "fades with the layer's opacity" do
    full, _ = frame_of(5, &.shadow=(true))
    half, _ = frame_of(5) { |s| s.shadow = true; s.opacity = 0.5 }
    half.cell_rows[3][11].char.should eq 'x'
    (cell_bg(full, 11, 3) & 0xff).should be < (cell_bg(half, 11, 3) & 0xff)
    (cell_bg(half, 11, 3) & 0xff).should be < 0xaa
  end

  it "tints the content seen through an unfilled layer" do
    tinted = ->(s : Style) { s.fill = false; s.tint = 0xff0000; s.tint_alpha = 0.5 }
    flat, _ = frame_of(nil, &tinted)
    layer, _ = frame_of(5, &tinted)
    cells(layer).should eq cells(flat)
  end

  it "follows the layer, leaving the content as it was" do
    w, box = frame_of(5, OptimizationFlag::DamageTracking, &.shadow=(true))
    w.repaint
    # Nothing changed: a carried-over plane folds the same shadow, once.
    once = cell_bg w, 11, 3
    w.repaint
    cell_bg(w, 11, 3).should eq once
    box.left = 12
    w.repaint
    cell_bg(w, 11, 3).should eq 0x0055aa
    cell_bg(w, 18, 3).should eq once
    w.cell_rows[3][18].char.should eq 'x'
  end
end
