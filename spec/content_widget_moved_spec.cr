require "./spec_helper"

include Crysterm

# A dock or splash forgets a content widget that left it, so it neither hands
# it back nor pulls it out of its new place when given another.
describe "Content widget taken elsewhere" do
  it "stays in the dock it moved to" do
    s = headless_screen(80, 24)
    a = Widget::DockWidget.new parent: s, title: "a", width: 20, height: 5
    b = Widget::DockWidget.new parent: s, title: "b", width: 20, height: 5
    view = Widget::Box.new
    a.widget = view
    b.widget = view
    a.widget.nil?.should be_true
    a.widget = Widget::Box.new
    b.widget.same?(view).should be_true
    view.parent.same?(b).should be_true
  end

  it "stays where it went from a splash" do
    s = headless_screen(80, 24)
    splash = Widget::SplashScreen.new parent: s, width: 20, height: 5
    view = Widget::Box.new
    splash.content_widget = view
    s.append view
    splash.content_widget.nil?.should be_true
    splash.content_widget = Widget::Box.new
    s.children.includes?(view).should be_true
  end

  it "is forgotten when destroyed" do
    s = headless_screen(80, 24)
    dock = Widget::DockWidget.new parent: s, title: "a", width: 20, height: 5
    view = Widget::Box.new
    dock.widget = view
    view.destroy
    dock.widget.nil?.should be_true
  end
end
