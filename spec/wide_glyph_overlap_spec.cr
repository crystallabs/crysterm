require "./spec_helper"

include Crysterm

# A box painted over one half of a 2-column glyph leaves the other half on its
# own. The terminal cannot show half a glyph, so that half reads as a blank;
# the lead alone used up two columns of the row and the overlapping widget's
# first cell was never sent.

private def wide_window(optimization = OptimizationFlag::None)
  Window.new(input: IO::Memory.new, output: IO::Memory.new, error: IO::Memory.new,
    width: 20, height: 4, default_quit_keys: false,
    force_unicode: true, full_unicode: true, optimization: optimization)
end

# Row *y* as the terminal shows it, after a repaint of *w*.
private def shown(w, em, y = 0)
  w.repaint
  out_io = w.output.as(IO::Memory)
  em.feed out_io.to_s
  out_io.clear
  em.lines[y].map(&.char).join.tr("\0", "~").rstrip
end

describe "a widget over half of a wide glyph" do
  it "shows its first column, and a blank for the glyph's left half" do
    w = wide_window
    em = TerminalEmulator.new 20, 4, Window::DEFAULT_ATTR
    Widget::Box.new parent: w, top: 0, left: 0, width: 8, height: 1, content: "漢字漢字"
    Widget::Box.new parent: w, top: 0, left: 3, width: 2, height: 1, content: "ab"
    shown(w, em).should eq "漢~ ab 字~"
  end

  it "leaves nothing of the glyph behind when the widget slides over it" do
    w = wide_window
    em = TerminalEmulator.new 20, 4, Window::DEFAULT_ATTR
    Widget::Box.new parent: w, top: 0, left: 0, width: 8, height: 1, content: "漢字漢字"
    box = Widget::Box.new parent: w, top: 0, left: 10, width: 2, height: 1, content: "ab"
    shown(w, em).should eq "漢~字~漢~字~  ab"
    box.left = 5
    shown(w, em).should eq "漢~字~ ab"
    box.left = 6
    shown(w, em).should eq "漢~字~漢~ab"
    box.left = 7
    shown(w, em).should eq "漢~字~漢~ ab"
  end

  it "brings the glyph back when the widget leaves, under damage tracking" do
    w = wide_window OptimizationFlag::DamageTracking
    em = TerminalEmulator.new 20, 4, Window::DEFAULT_ATTR
    Widget::Box.new parent: w, top: 0, left: 0, width: 8, height: 1, content: "漢字漢字"
    box = Widget::Box.new parent: w, top: 0, left: 3, width: 1, height: 1, content: "x"
    shown(w, em).should eq "漢~ x漢~字~"
    box.top = 2
    shown(w, em).should eq "漢~字~漢~字~"
    em.lines[2][3].char.should eq 'x'
  end
end
