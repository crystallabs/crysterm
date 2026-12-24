require "./spec_helper"

include Crysterm

# An opaque picture drawn into the terminal's cells hides them: a cell that
# changes under it is not sent, which would erase the picture, but kept until
# the picture no longer hides it (`Window#protect_region`).

private SIXEL = "\eP0;1;0q"

private def protect_window(output : IO::Memory, optimization = OptimizationFlag::DamageTracking)
  s = Window.new(input: IO::Memory.new, output: output, error: IO::Memory.new,
    width: 40, height: 12, default_quit_keys: false, optimization: optimization)
  s.screen.cell_pixel_width = 10
  s.screen.cell_pixel_height = 20
  s
end

private def solid(alpha = 255u8) : PNGGIF::Bitmap
  Array.new(8) { Array.new(8) { |x| PNGGIF::Pixel.new(200u8, 10u8, 10u8, x == 0 ? alpha : 255u8) } }
end

private def frame(s : Window, buf : IO::Memory) : String
  buf.clear
  s.repaint
  buf.to_s
end

private def label(s, left, content, width = 6, top = 2)
  Widget::Box.new parent: s, left: left, top: top, width: width, height: 1, content: content
end

# A picture that leaves the cells under it to what is painted below it.
private def picture(s)
  Widget::Media::Sixel.new parent: s, top: 1, left: 10, width: 8, height: 4, style: Style.new(fill: false)
end

describe "Window#protect_region" do
  it "leaves the cells out of that frame, and sends them with the next" do
    buf = IO::Memory.new
    s = protect_window buf
    l = label s, 0, "one"
    frame s, buf
    protecting = true
    s.on(Event::Composited) { s.protect_region Rect.new(0, 2, 2, 1) if protecting }
    l.content = "ABC"
    emitted = frame s, buf
    emitted.should contain("C")
    emitted.should_not contain("A")
    frame(s, buf).should_not contain("A")
    protecting = false
    frame(s, buf).should contain("AB")
    frame(s, buf).should_not contain("AB")
  ensure
    s.try &.destroy
  end
end

describe "the cells under a picture" do
  it "are not sent while an opaque one hides them, and are once it is gone" do
    buf = IO::Memory.new
    s = protect_window buf
    under = label s, 11, "one"
    m = picture s
    m.bitmap = solid
    3.times { frame s, buf }
    under.content = "two"
    emitted = frame s, buf
    emitted.should_not contain("two")
    emitted.should_not contain(SIXEL)
    m.hide
    frame(s, buf).should contain("two")
  ensure
    s.try &.destroy
  end

  it "are sent when the picture lets them through, and the picture after them" do
    buf = IO::Memory.new
    s = protect_window buf
    under = label s, 11, "one"
    m = picture s
    m.bitmap = solid 0u8
    3.times { frame s, buf }
    under.content = "two"
    emitted = frame s, buf
    emitted.index!("two").should be < emitted.index!(SIXEL)
    # One sized by an assumed cell size may leave part of its cells showing.
    m.bitmap = solid
    m.cell_pixel_width = 9
    3.times { frame s, buf }
    under.content = "six"
    emitted = frame s, buf
    emitted.index!("six").should be < emitted.index!(SIXEL)
  ensure
    s.try &.destroy
  end

  it "do not reach the picture when it becomes transparent without them" do
    buf = IO::Memory.new
    s = protect_window buf
    under = label s, 11, "one"
    m = picture s
    m.bitmap = solid
    3.times { frame s, buf }
    under.content = "two"
    frame(s, buf).should_not contain("two")
    m.bitmap = solid 0u8
    emitted = frame s, buf
    emitted.index!("two").should be < emitted.index!(SIXEL)
  ensure
    s.try &.destroy
  end

  it "are left alone when the rest of their row is erased" do
    buf = IO::Memory.new
    s = protect_window buf, OptimizationFlag::BCE
    m = picture s
    m.bitmap = solid
    l = label s, 0, "aa"
    3.times { frame s, buf }
    l.content = ""
    emitted = frame s, buf
    emitted.should_not contain("\e[K")
    emitted.should contain("  ")
    emitted.should_not contain(SIXEL)
  ensure
    s.try &.destroy
  end

  it "have the picture sent again when they were invalidated or the screen cleared, by a Rendered listener too" do
    buf = IO::Memory.new
    s = protect_window buf
    m = picture s
    m.bitmap = solid
    3.times { frame s, buf }
    s.invalidate_region 0, 40, 0, 12
    frame(s, buf).should contain(SIXEL)
    frame(s, buf).should_not contain(SIXEL)
    [-> { s.realloc; nil }, -> { s.invalidate_region 0, 40, 0, 12; nil }].each do |lose|
      pending = true
      sub = s.on(Event::Rendered) do
        lose.call if pending
        pending = false
      end
      frame s, buf
      frame(s, buf).should contain(SIXEL)
      frame(s, buf).should_not contain(SIXEL)
      sub.off
    end
  ensure
    s.try &.destroy
  end
end
