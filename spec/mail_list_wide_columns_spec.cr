require "./spec_helper"

include Crysterm

# The mail suites' lists line their columns up by display width, so a name in
# wide characters doesn't push the columns after it out of line.

private WIDE = "山田太郎"

# The cell column of the first *ch* on row *y*.
private def column_of(s, y, ch)
  (0...s.awidth).find { |x| cell_char(s, x, y) == ch }
end

private def aligned(s, ch = '@')
  s.repaint
  a = column_of(s, 0, ch)
  a.should_not be_nil
  column_of(s, 1, ch).should eq a
end

private def screen
  headless_screen(90, 10)
end

describe "mail lists with wide text" do
  it "aligns Pine::AddressBook" do
    s = screen
    Widget::Pine::AddressBook.new [Widget::Pine::Contact.new("a", WIDE, "@"), Widget::Pine::Contact.new("b", "Jo", "@")], parent: s, width: 90, height: 5
    aligned s
  end

  it "aligns Pine::MessageIndex, a long name cut to its column" do
    s = screen
    Widget::Pine::MessageIndex.new [Widget::Pine::Message.new(WIDE * 4, "@"), Widget::Pine::Message.new("Jo", "@")], parent: s, width: 90, height: 5
    aligned s
  end

  it "aligns Mutt::MessageIndex, a long name cut to its column" do
    s = screen
    Widget::Mutt::MessageIndex.new [Widget::Mutt::Message.new(WIDE * 4, "@"), Widget::Mutt::Message.new("Jo", "@")], parent: s, width: 90, height: 5
    aligned s
  end

  it "aligns Pine::OptionList" do
    s = screen
    text = Widget::Pine::OptionKind::Text
    Widget::Pine::OptionList.new [Widget::Pine::OptionList::Option.new(WIDE, text, "@", value: WIDE), Widget::Pine::OptionList::Option.new("Jo", text, "@", value: "v")], parent: s, width: 90, height: 5
    aligned s
  end
end
