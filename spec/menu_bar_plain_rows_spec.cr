require "./spec_helper"

include Crysterm

# Rows without a menu (a separator, a plain item) sit between the titles; menus
# still belong to their own titles.
private def mixed_bar
  s = headless_screen(80, 24)
  bar = Widget::MenuBar.new parent: s, top: 0, left: 0, width: 80, height: 1
  file = bar.add_menu "&File", [Crysterm::Action.new("New")]
  bar.add_separator
  bar.add_item("Run") { }
  help = bar.add_menu "&Help", [Crysterm::Action.new("About")]
  s.repaint
  {s, bar, file, help}
end

private def press(bar, key)
  bar.emit Crysterm::Event::KeyPress, Crysterm::Event::KeyPress.new('\0', key)
end

describe Crysterm::Widget::MenuBar do
  it "opens the menu of the title the cursor is on" do
    _, bar, _, help = mixed_bar
    bar.focus
    bar.current_index = 3
    press bar, Tput::Key::Down
    help.visible?.should be_true
    bar.open_index.should eq 1
  end

  it "opens nothing from a row without a menu" do
    _, bar, file, help = mixed_bar
    bar.focus
    bar.current_index = 2
    press bar, Tput::Key::Down
    bar.open_index.should be_nil
    (file.visible? || help.visible?).should be_false
  end

  it "places and highlights an opened menu by its title" do
    s, bar, _, help = mixed_bar
    bar.open_menu 1
    s.repaint
    help.aleft.should eq bar.item_boxes[3].aleft
    bar.current_index.should eq 3
    bar.item_boxes.map(&.state.selected?).should eq [false, false, false, true]
  end

  it "keeps the menus when a row without one is removed" do
    _, bar, file, help = mixed_bar
    bar.remove_item 1
    bar.menus.size.should eq 2
    bar.remove_item 2
    bar.menus.size.should eq 1
    bar.menus[0].same?(file).should be_true
    help.window?.nil?.should be_true
  end
end
