require "./spec_helper"

include Crysterm

# A popped-up menu dismissed from inside its own `AboutToHide`, once.
describe "Menu AboutToHide" do
  it "is announced once when the handler destroys the menu" do
    s = headless_screen(80, 24)
    menu = Widget::Menu.new parent: s
    menu.add_action "Copy"
    count = 0
    menu.on(Crysterm::Event::AboutToHide) do
      count += 1
      menu.destroy if count < 10
    end
    menu.popup 2, 2
    menu.hide_popup
    count.should eq 1
    s.popup_grab_active?.should be_false
    s.children.includes?(menu).should be_false
  end

  it "is announced once when the handler hides the menu itself" do
    s = headless_screen(80, 24)
    menu = Widget::Menu.new parent: s
    menu.add_action "Copy"
    count = 0
    menu.on(Crysterm::Event::AboutToHide) do
      count += 1
      menu.hide_popup if count < 10
    end
    menu.popup 2, 2
    menu.hide_popup
    count.should eq 1
    menu.visible?.should be_false
  end
end
