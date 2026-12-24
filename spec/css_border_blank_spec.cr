require "./spec_helper"

include Crysterm

# An undefined `var(--x)` collapses to "" before reaching a property, and the
# declaration is dropped.
describe "CSS border blank shorthand" do
  it "does not draw a frame" do
    s = Style.new
    Crysterm::CSS::Properties.apply(s, "border", "")
    s.border.any?.should be_false
  end

  it "keeps the frame a lower rule set" do
    s = Style.new
    Crysterm::CSS::Properties.apply(s, "border", "2ch double red")
    Crysterm::CSS::Properties.apply(s, "border", " ")
    s.border.left.should eq 2
    s.border.type.should eq BorderType::Double
  end

  it "drops a border whose variable is undefined" do
    without_default_theme do
      window = headless_screen(40, 20)
      box = Widget::Box.new parent: window, width: 10, height: 4
      window.stylesheet = "Box { border: var(--frame); }"
      window.apply_stylesheet
      box.styles.normal.border.any?.should be_false
    end
  end
end
