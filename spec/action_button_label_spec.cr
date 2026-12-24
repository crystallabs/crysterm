require "./spec_helper"

include Crysterm

# Buttons presenting an `Action` follow its text (Qt's `QAction::changed`).
describe "Action text on buttons" do
  it "re-labels a ToolBar button and re-packs the ones after it" do
    s = headless_screen(80, 24)
    bar = Widget::ToolBar.new parent: s, width: 40, height: 1
    play = Crysterm::Action.new "&Play"
    first = bar.add_action play
    second = bar.add_action Crysterm::Action.new("Stop")
    s.repaint
    play.text = "Pause it"
    bar.items.should eq ["Pause it", "Stop"]
    s.repaint
    row_text(s, 0).should contain "Pause it"
    second.aleft.should eq first.aleft + 10
  end

  it "re-labels a ToolButton, without the mnemonic marker" do
    s = headless_screen(80, 24)
    act = Crysterm::Action.new "&Play"
    button = Widget::ToolButton.new parent: s, default_action: act
    button.text.should eq "Play"
    act.text = "Pau&se"
    button.text.should eq "Pause"
  end

  it "keeps a ToolButton label set over the action's while its text stays" do
    s = headless_screen(80, 24)
    act = Crysterm::Action.new "Play"
    button = Widget::ToolButton.new parent: s, default_action: act
    button.text = "Go"
    act.enabled = false
    button.text.should eq "Go"
    button.default_action = nil
    act.text = "Pause"
    button.text.should eq "Go"
  end
end
