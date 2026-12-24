require "./spec_helper"

include Crysterm

# Going back with the Back button keeps it looking focused, as it still is.
describe "Wizard Back button" do
  it "keeps its focused state across a page change" do
    s = headless_screen(80, 24)
    wiz = Widget::Wizard.new parent: s, width: 40, height: 10
    3.times { |i| wiz.add_page "Page #{i}", Widget::Box.new }
    wiz.current_index = 2
    wiz.back_button.focus
    wiz.back
    wiz.current_index.should eq 1
    wiz.back_button.focused?.should be_true
    wiz.back_button.state.focused?.should be_true
    wiz.back
    wiz.back_button.disabled?.should be_true
    wiz.advance
    wiz.back_button.disabled?.should be_false
  end
end
