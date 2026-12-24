require "./spec_helper"

include Crysterm

# `MainWindow`'s slots take a widget that is already its child (built with
# `parent: main`): appending it detaches it first, which must not empty the
# slot it was just given.
describe "MainWindow slots given an existing child" do
  it "keeps a dock and a tool bar" do
    s = headless_screen(40, 10)
    main = Widget::MainWindow.new parent: s
    dock = main.add_dock Widget::DockWidget.new(parent: main, title: "Files")
    bar = main.add_tool_bar Widget::ToolBar.new(parent: main)
    main.docks.map(&.uid).should eq [dock.uid]
    main.tool_bars.map(&.uid).should eq [bar.uid]
  end

  it "keeps the bars and the central widget, and lays them out" do
    s = headless_screen(40, 10)
    main = Widget::MainWindow.new parent: s
    menu = Widget::MenuBar.new parent: main
    status = Widget::StatusBar.new parent: main
    central = Widget::Box.new parent: main, width: 3, height: 2
    main.menu_bar = menu
    main.status_bar = status
    main.central_widget = central
    main.menu_bar?.same?(menu).should be_true
    main.status_bar?.same?(status).should be_true
    main.central_widget.same?(central).should be_true
    s.repaint
    {central.atop, central.awidth, central.aheight}.should eq({1, 40, 8})
  end
end
