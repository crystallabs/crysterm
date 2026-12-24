require "./spec_helper"

include Crysterm

# `#hide` on a popped-up menu is a full dismissal: nothing of the popup
# session — the modal grab, an open submenu — may outlive the visible menu.
describe "Menu#hide while popped up" do
  it "releases the grab and closes the submenu" do
    s = headless_screen(80, 24)
    menu = Widget::Menu.new parent: s
    menu.add_submenu "More", [Crysterm::Action.new("Paste")]
    hidden = 0
    menu.on(Crysterm::Event::AboutToHide) { hidden += 1 }
    before = s.children.size
    menu.popup 2, 2
    s.repaint
    menu.hover_item 0
    s.children.size.should eq before + 1
    menu.hide
    menu.visible?.should be_false
    hidden.should eq 1
    s.popup_grab_active?.should be_false
    s.children.size.should eq before
  end
end
