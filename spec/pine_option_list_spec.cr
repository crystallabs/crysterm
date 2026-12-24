require "./spec_helper"

include Crysterm

private def pol_options
  [
    Crysterm::Widget::Pine::OptionList::Option.new("line-wrap",
      Crysterm::Widget::Pine::OptionKind::Toggle,
      "Wrap long lines", value: "true"),
    Crysterm::Widget::Pine::OptionList::Option.new("signature",
      Crysterm::Widget::Pine::OptionKind::Text,
      "Signature", value: "hi"),
    Crysterm::Widget::Pine::OptionList::Option.new("tab-width",
      Crysterm::Widget::Pine::OptionKind::Number,
      "Spaces per tab", value: "4"),
    Crysterm::Widget::Pine::OptionList::Option.new("theme",
      Crysterm::Widget::Pine::OptionKind::Choice,
      "Color theme", value: "dark", allowed: %w[dark light solarized]),
  ]
end

private def press(w, char : Char = '\0', key : Tput::Key? = nil)
  w.handle_key_press Crysterm::Event::KeyPress.new(char, key)
end

describe "Pine::OptionList" do
  it "toggles a Toggle option and fires the callback" do
    s = headless_screen(80, 24)
    fired = [] of String
    opts = pol_options
    opts[0].callback = ->(v : String) { fired << v; nil }
    ol = Crysterm::Widget::Pine::OptionList.new opts, parent: s

    ol.current_index = 0
    ol.records[0].on?.should be_true
    ol.activate # Enter
    ol.records[0].on?.should be_false
    fired.should eq ["false"]

    # Space also toggles.
    press ol, ' '
    ol.records[0].on?.should be_true
    fired.should eq ["false", "true"]
  end

  it "advances a Choice option through its allowed values, wrapping" do
    s = headless_screen(80, 24)
    ol = Crysterm::Widget::Pine::OptionList.new pol_options, parent: s

    ol.current_index = 3
    ol.value("theme").should eq "dark"
    ol.activate
    ol.value("theme").should eq "light"
    ol.activate
    ol.value("theme").should eq "solarized"
    ol.activate # wraps back to the first
    ol.value("theme").should eq "dark"
  end

  it "edits a Text option inline and commits on Enter" do
    s = headless_screen(80, 24)
    fired = [] of String
    opts = pol_options
    opts[1].callback = ->(v : String) { fired << v; nil }
    ol = Crysterm::Widget::Pine::OptionList.new opts, parent: s

    ol.current_index = 1
    ol.activate # begin editing ("hi")
    ol.editing?.should be_true
    press ol, 'X'
    press ol, key: Tput::Key::Enter # commit
    ol.editing?.should be_false
    ol.value("signature").should eq "hiX"
    fired.should eq ["hiX"]
  end

  it "rejects non-digits while editing a Number and cancels on Esc" do
    s = headless_screen(80, 24)
    ol = Crysterm::Widget::Pine::OptionList.new pol_options, parent: s

    ol.current_index = 2
    ol.activate                      # begin editing ("4")
    press ol, 'a'                    # rejected
    press ol, '2'                    # accepted
    press ol, key: Tput::Key::Escape # cancel, discard
    ol.editing?.should be_false
    ol.value("tab-width").should eq "4"
    ol.records[2].to_i.should eq 4
  end

  # A mouse click selects the clicked row before activating it, so an edit in
  # progress must commit to the row where it began, not the clicked row.
  it "commits an in-progress edit to its own row when another row is activated" do
    s = headless_screen(80, 24)
    ol = Crysterm::Widget::Pine::OptionList.new pol_options, parent: s

    ol.current_index = 1
    ol.activate   # begin editing row 1 ("hi")
    press ol, 'X' # buffer -> "hiX"

    # Simulate a click on row 3 (theme): selection moves first, then activates.
    ol.current_index = 3
    ol.activate

    ol.editing?.should be_false
    ol.value("signature").should eq "hiX" # committed to the edited row
    ol.value("theme").should eq "dark"    # the clicked row is untouched
  end

  it "#value returns the current value and nil for unknown names" do
    s = headless_screen(80, 24)
    ol = Crysterm::Widget::Pine::OptionList.new pol_options, parent: s

    ol.value("line-wrap").should eq "true"
    ol.value("nope").should be_nil
  end

  it "erases with ^H as with Backspace while editing, a whole cluster at a time" do
    s = headless_screen(80, 24)
    ol = Crysterm::Widget::Pine::OptionList.new pol_options, parent: s
    ol.current_index = 1
    ol.activate
    press ol, 'e'
    press ol, '\u0301'
    ol.handle_key_press Crysterm::Event::KeyPress.new('\b', Tput::Key::CtrlH)
    ol.handle_key_press Crysterm::Event::KeyPress.new('\0', Tput::Key::Backspace)
    ol.commit_edit
    ol.value("signature").should eq "h"
  end
end
