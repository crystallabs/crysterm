require "./spec_helper"

include Crysterm

private def normalized(selector)
  Crysterm::CSS::Selectors.normalize selector
end

private def rgb(name)
  Colors.convert name
end

describe "CSS selector whitespace" do
  it "folds whitespace outside quotes and inside attribute selectors" do
    normalized("Form:focus\n\tButton").should eq "Form:focus Button"
    normalized("Form  >\n  Button").should eq "Form > Button"
    normalized("CheckBox[ Checked ]").should eq "CheckBox[checked]"
    normalized("A[ data-x ~= 'a  [b]' i ] B").should eq "A[data-x~='a  [b]' i] B"
    normalized("A:not([ flat ])").should eq "A:not([flat])"
    normalized("Box .a").should eq "Box .a"
  end

  it "keeps a state of the ancestor on the ancestor across a line break" do
    without_default_theme do
      window = headless_screen(40, 20)
      box = Widget::Box.new parent: window, width: 10, height: 4
      label = Widget::Label.new parent: box, width: 3, height: 1
      window.stylesheet = "Box:hover\n\tLabel { color: red; }"
      window.apply_stylesheet
      label.styles.own_hovered?.should be_false
      label.styles.normal.fg.should be_nil
      box.state = :hovered
      window.apply_stylesheet
      label.styles.normal.fg.should eq rgb("red")
    end
  end

  it "follows an attribute whose selector is spelled with spaces" do
    without_default_theme do
      window = headless_screen(40, 20)
      check = Widget::CheckBox.new parent: window, width: 10, height: 1
      window.stylesheet = "CheckBox[ checked ] { color: red; }"
      window.apply_stylesheet
      check.styles.normal.fg.should be_nil
      check.checked = true
      window.apply_stylesheet
      check.styles.normal.fg.should eq rgb("red")
      check.checked = false
      window.apply_stylesheet
      check.styles.normal.fg.should be_nil
    end
  end
end
