require "./spec_helper"

include Crysterm

private def cascaded(css, &)
  without_default_theme do
    s = headless_screen(40, 20)
    b = Widget::Box.new parent: s, top: 0, left: 0, width: 10, height: 4
    s.stylesheet = css
    s.apply_stylesheet
    yield b, b.styles.normal
  end
end

describe "CSS property declared twice in one rule" do
  it "applies the later value after the shorthand between the two" do
    cascaded("Box { padding-left: 4; padding: 0; padding-left: 1; }") do |_, style|
      style.padding.left.should eq 1
      style.padding.top.should eq 0
    end
    cascaded("Box { border-left: 2ch solid; border: none; border-left: 1ch solid; }") do |_, style|
      style.border.left.should eq 1
      style.border.right.should eq 0
    end
  end

  it "keeps the earlier value when the later one is invalid" do
    cascaded("Box { color: red; color: oklch(0.7 0.1 200); }") do |_, style|
      style.fg.should eq Colors.convert("red")
    end
  end

  it "lets the last valid value win" do
    cascaded("Box { color: red; color: blue; }") do |_, style|
      style.fg.should eq Colors.convert("blue")
    end
    cascaded("Box { width: 5ch; height: 2; width: 7ch; }") do |box, _|
      box.width.should eq 7
      box.height.should eq 2
    end
  end

  it "keeps !important above a later normal value" do
    cascaded("Box { color: red !important; color: blue; color: yellow !important; color: blue; }") do |_, style|
      style.fg.should eq Colors.convert("yellow")
    end
  end

  it "takes the later place in a keyframe" do
    sheet = Crysterm::CSS::Stylesheet.parse(
      "@keyframes k { 0% { padding-left: 4; padding: 0; padding-left: 1; } }")
    sheet.keyframes["k"][0][1][0][1].to_a.should eq [{"padding", "0"}, {"padding-left", "1"}]
  end
end
