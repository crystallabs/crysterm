require "./spec_helper"

# A block's text holds no line break, so one an entity stands for is a space.

describe "Markdown entities for line breaks" do
  it "reads them as spaces" do
    doc = Crysterm::TextDocument.from_markdown("a&#10;b&#13;&#10;c&#8233;d\n\n# h&#10;i\n\n- &#10;j")
    doc.blocks.map(&.text).should eq ["a b c d", "h i", "j"]
    # A position is a character, a block separator one more.
    doc.to_plain_text.count('\n').should eq doc.block_count - 1
    doc.cursor(0, 3).selected_text.should eq "a b"
  end
end
