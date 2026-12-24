require "./spec_helper"

describe "LineChart text in wide characters" do
  it "advances the legend by display columns" do
    s = headless_screen(50, 14)
    s.full_unicode = true
    pending! "full_unicode unavailable in this environment" unless s.full_unicode_effective?
    chart = Crysterm::Widget::Graph::LineChart.new parent: s, top: 0, left: 0, width: 50, height: 14,
      type: Crysterm::Widget::Media::Type::Glyph
    chart.add_line "温度計", [{0, 0}, {1, 1}]
    chart.add_line "abc", [{0, 0}, {1, 1}]
    s.repaint

    swatch = cell_char(s, 0, 0)
    # Swatch, space, three two-column glyphs, two spaces.
    cell_char(s, 10, 0).should eq swatch
    row_text(s, 0, 12..14).should eq "abc"
    cell_char(s, 6, 0).should eq '計'
  ensure
    s.try &.destroy
  end

  it "reserves the left margin for the display width of the tick labels" do
    s = headless_screen(50, 14)
    s.full_unicode = true
    pending! "full_unicode unavailable in this environment" unless s.full_unicode_effective?
    chart = Crysterm::Widget::Graph::LineChart.new parent: s, top: 0, left: 0, width: 50, height: 14,
      show_legend: false, type: Crysterm::Widget::Media::Type::Glyph
    chart.axis_y.label_format = "%.0f万円"
    chart.axis_y.minimum = 0.0
    chart.axis_y.maximum = 8.0
    chart.add_line "a", [{0, 0}, {1, 8}]
    s.repaint
    # One blank column, then the five the label takes.
    cell_char(s, 1, 0).should eq '8'
    cell_char(s, 2, 0).should eq '万'
    cell_char(s, 4, 0).should eq '円'
  ensure
    s.try &.destroy
  end
end
