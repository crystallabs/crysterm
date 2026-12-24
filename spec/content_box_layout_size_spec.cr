require "./spec_helper"

include Crysterm

# `box-sizing: content-box` is about the size a widget declares for itself. A
# size its layout assigns is the slot the whole box goes in, frame included.

private def content_box(parent, **options)
  w = Widget::Box.new **options, parent: parent, style: Style.new(border: true)
  w.box_sizing = Widget::BoxSizing::ContentBox
  w
end

private def container(s, layout, width = 20, height = 10)
  Widget::Box.new parent: s, top: 0, left: 0, width: width, height: height, layout: layout
end

describe "content-box under a layout" do
  it "fits a stretched child of a VBox and an HBox into its slot" do
    s = headless_screen 40, 20
    v = container s, Layout::VBox.new
    children = Array.new(2) { content_box v }
    h = container s, Layout::HBox.new
    across = Array.new(2) { content_box h }
    s.repaint

    children.map(&.size).should eq [Size.new(20, 5), Size.new(20, 5)]
    children.map(&.last_rendered_position.yi).should eq [0, 5]
    across.map(&.size).should eq [Size.new(10, 10), Size.new(10, 10)]
    across.map(&.last_rendered_position.xi).should eq [0, 10]
  end

  it "fits a Grid cell" do
    s = headless_screen 40, 20
    g = container s, Layout::Grid.new(rows: 2, columns: 2)
    cell = content_box g
    s.repaint
    cell.size.should eq Size.new(10, 5)
  end

  it "still adds the frame to a size the child declares" do
    s = headless_screen 40, 20
    v = container s, Layout::VBox.new
    child = content_box v, height: 2
    rest = content_box v
    s.repaint
    child.size.should eq Size.new(20, 4)
    rest.size.should eq Size.new(20, 6)
  end

  it "measures min and max as the content, like the declared size" do
    s = headless_screen 40, 20
    v = container s, Layout::VBox.new
    child = content_box v
    child.max_width = 6
    s.repaint
    child.awidth.should eq 8
  end

  it "drops a border the slot has no room for" do
    s = headless_screen 40, 20
    v = container s, Layout::VBox.new, height: 1
    child = content_box v
    s.repaint
    child.aheight.should eq 1
    child.ivertical.should eq 0
    s.cell_rows[1][0].char.should eq ' '
  end
end
