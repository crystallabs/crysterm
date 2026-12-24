require "./spec_helper"

private def stacked_rows(values)
  s = headless_screen(20, 8)
  Crysterm::Widget::Graph::StackedBar.new parent: s, top: 0, left: 0, width: 20, height: 8,
    bar_width: 1, bar_spacing: 0, values: values
  s.repaint
  Array.new(8) { |y| row_text s, y, 0..1 }
ensure
  s.try &.destroy
end

describe Crysterm::Widget::Graph::StackedBar do
  it "fits the scale to a bar that has a non-finite segment" do
    # The first bar is 100 high, the second 50.
    stacked_rows([[Float64::NAN, 100.0], [50.0]]).should eq ["█ "] * 4 + ["██"] * 4
  end

  it "draws a bar whose segments nearly cancel out" do
    values = [[0.1, 0.2, -0.3]]
    values[0].sum.should be > 0.0
    stacked_rows(values).should eq ["█ "] * 8
  end
end
