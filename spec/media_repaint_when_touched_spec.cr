require "./spec_helper"

include Crysterm

# A picture drawn into the terminal's cells (sixel, ReGIS, iTerm2) stays there
# until something is written over it: it is sent when it changes and when the
# window wrote over it (`Window#overdrawn?`), not after every render.

private def touch_window(output : IO::Memory, optimization = OptimizationFlag::DamageTracking)
  Window.new(input: IO::Memory.new, output: output, error: IO::Memory.new,
    width: 40, height: 12, default_quit_keys: false, optimization: optimization)
end

# One see-through column, so the cells under it are sent as they change.
private def picture(red = 200u8) : PNGGIF::Bitmap
  Array.new(8) { Array.new(8) { |x| PNGGIF::Pixel.new(red, 10u8, 10u8, x == 0 ? 0u8 : 255u8) } }
end

private def frame(s : Window, buf : IO::Memory) : String
  buf.clear
  s.repaint
  buf.to_s
end

private def label(s, left, content, top = 3)
  Widget::Box.new parent: s, left: left, top: top, width: 6, height: 1, content: content
end

{% for backend in [{"Sixel", "\eP0;1;0q"}, {"Regis", "\ePp"}, {"Iterm", "\e]1337;File="}] %}
  describe "Media::{{ backend[0].id }} between renders" do
    it "is not sent again while nothing touches it" do
      buf = IO::Memory.new
      s = touch_window buf
      m = Widget::Media::{{ backend[0].id }}.new parent: s, top: 1, left: 10, width: 8, height: 4,
        cell_pixel_width: 10, cell_pixel_height: 20
      m.bitmap = picture
      a = label s, 0, "aa"
      b = label s, 30, "bb"
      frame(s, buf).scan({{ backend[1] }}).size.should eq 1
      frame(s, buf).should_not contain({{ backend[1] }})
      a.content = "xx"
      b.content = "yy"
      emitted = frame s, buf
      emitted.should contain("xx")
      emitted.should contain("yy")
      emitted.should_not contain({{ backend[1] }})
    ensure
      s.try &.destroy
    end

    it "is sent again, after the cells, when the window wrote over it" do
      buf = IO::Memory.new
      s = touch_window buf
      m = Widget::Media::{{ backend[0].id }}.new parent: s, top: 1, left: 10, width: 8, height: 4,
        cell_pixel_width: 10, cell_pixel_height: 20
      m.bitmap = picture
      2.times { frame s, buf }
      # One cell of it, every cell, and a screen clear.
      s.invalidate_region 12, 13, 2, 3
      emitted = frame s, buf
      emitted.index!("\e[3;13H").should be < emitted.index!({{ backend[1] }})
      frame(s, buf).should_not contain({{ backend[1] }})
      s.invalidate_region 0, s.awidth, 0, s.aheight
      emitted = frame s, buf
      emitted.rindex!("\e[5;").should be < emitted.index!({{ backend[1] }})
      frame(s, buf).should_not contain({{ backend[1] }})
      s.realloc
      frame(s, buf).should contain({{ backend[1] }})
      frame(s, buf).should_not contain({{ backend[1] }})
    ensure
      s.try &.destroy
    end

    it "is sent again when it changes, moves or is shown" do
      buf = IO::Memory.new
      s = touch_window buf
      m = Widget::Media::{{ backend[0].id }}.new parent: s, top: 1, left: 10, width: 8, height: 4,
        cell_pixel_width: 10, cell_pixel_height: 20
      m.bitmap = picture
      2.times { frame s, buf }
      [-> { m.bitmap = picture 20u8; nil }, -> { m.left = 11; nil }, -> { m.width = 6; nil }].each do |change|
        change.call
        frame(s, buf).should contain({{ backend[1] }})
        frame s, buf
        frame(s, buf).should_not contain({{ backend[1] }})
      end
      m.hide
      2.times { frame(s, buf).should_not contain({{ backend[1] }}) }
      m.show
      frame(s, buf).should contain({{ backend[1] }})
    ensure
      s.try &.destroy
    end

    it "is sent after every render with repaint_every_frame" do
      buf = IO::Memory.new
      s = touch_window buf
      m = Widget::Media::{{ backend[0].id }}.new parent: s, top: 1, left: 10, width: 8, height: 4,
        cell_pixel_width: 10, cell_pixel_height: 20
      m.bitmap = picture
      m.repaint_every_frame = true
      3.times { frame(s, buf).scan({{ backend[1] }}).size.should eq 1 }
    ensure
      s.try &.destroy
    end
  end
{% end %}

describe "a picture drawn into the cells" do
  it "is sent again when the rest of its row is erased from beside it" do
    buf = IO::Memory.new
    s = touch_window buf, OptimizationFlag::BCE
    m = Widget::Media::Sixel.new parent: s, top: 1, left: 10, width: 8, height: 4,
      cell_pixel_width: 10, cell_pixel_height: 20
    m.bitmap = picture
    a = label s, 0, "aa"
    2.times { frame s, buf }
    frame(s, buf).should_not contain("\eP0;1;0q")
    a.content = ""
    emitted = frame s, buf
    emitted.should contain("\e[K")
    emitted.index!("\e[K").should be < emitted.index!("\eP0;1;0q")
  ensure
    s.try &.destroy
  end

  it "keeps its uncovered parts while what covers it repaints" do
    buf = IO::Memory.new
    s = touch_window buf
    m = Widget::Media::Sixel.new parent: s, top: 1, left: 10, width: 8, height: 4,
      cell_pixel_width: 10, cell_pixel_height: 20
    m.bitmap = picture
    menu = label s, 11, "one"
    frame(s, buf).scan("\eP0;1;0q").size.should be > 1
    2.times { frame s, buf }
    menu.content = "two"
    emitted = frame s, buf
    emitted.should contain("two")
    emitted.should_not contain("\eP0;1;0q")
  ensure
    s.try &.destroy
  end
end
