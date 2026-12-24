require "./spec_helper"

describe "Markdown task item with a hard break after its marker" do
  it "keeps the first character of the next line" do
    doc = Crysterm::TextDocument.from_markdown("- [x]\\\nword\n- [ ] b")
    doc.blocks.map(&.text).should eq ["", "word", "b"]
    doc.blocks[0].block_format.checked?.should be_true
  end
end
