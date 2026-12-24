require "./spec_helper"

include Crysterm

# A picture drawn into the terminal's cells stays in the ones a scroll moves it
# away from until they are sent again. A blank row it leaves for another blank
# row differs in nothing Crysterm compares, so the picture has them sent.

describe "a picture in a scrolled view" do
  it "has the cells it leaves sent with the frame that moves it" do
    buf = IO::Memory.new
    s = Window.new input: IO::Memory.new, output: buf, error: IO::Memory.new,
      width: 40, height: 12, default_quit_keys: false
    # Narrower than the window, or the terminal would scroll it, picture and all.
    view = Widget::Box.new parent: s, top: 0, left: 0, width: 30, height: 12, scrollable: true
    Widget::Box.new parent: view, top: 30, left: 0, width: 5, height: 1, content: "end"
    m = Widget::Media::Sixel.new parent: view, top: 4, left: 2, width: 8, height: 4,
      cell_pixel_width: 10, cell_pixel_height: 20
    m.bitmap = red_bitmap
    2.times { s.repaint }

    buf.clear
    view.scroll 2, always: true
    s.repaint
    emitted = buf.to_s
    # From rows 5..8 to rows 3..6: rows 7 and 8 hold its lower half still.
    at = emitted.index! "\e[3;3H\eP0;1;0q"
    [7, 8].each { |row| emitted.index!("\e[#{row};3H#{" " * 8}").should be < at }

    buf.clear
    s.repaint
    buf.to_s.should_not contain("\eP0;1;0q")
  ensure
    s.try &.destroy
  end
end
