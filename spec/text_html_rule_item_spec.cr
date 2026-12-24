require "./spec_helper"

# A list item that is a rule (`- ***`) is an `<hr>` inside its own `<li>`.

describe "HTML list item that is a rule" do
  it "opens the item and counts it" do
    doc = Crysterm::TextDocument.from_markdown("1. a\n2. ***\n\ntext\n\n- ***\n- b")
    doc.to_html.should contain "<li>a</li>\n<li><hr></li></ol>"
    back = Crysterm::TextDocument.from_html(doc.to_html)
    back.blocks.map(&.block_format.horizontal_rule?).should eq doc.blocks.map(&.block_format.horizontal_rule?)
    back.blocks.map(&.block_format.list_format.nil?).should eq [false, false, true, false, false]
  end
end
