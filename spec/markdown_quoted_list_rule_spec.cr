require "./spec_helper"

# A quoted list whose item is a rule is written with a blank line above the
# item; that line keeps the quote's `>`, so the quote and its list stay one.

describe "Markdown export of a rule item in a quoted list" do
  it "keeps the quote and the list whole" do
    doc = Crysterm::TextDocument.from_markdown("> 1. a\n> 2. ***\n> 3. b")
    back = Crysterm::TextDocument.from_markdown(doc.to_markdown)
    [doc, back].each do |d|
      d.blocks.map(&.block_format.quote_level).should eq [1, 1, 1]
      d.blocks.map(&.block_format.top_margin).should eq [0, 0, 0]
      d.blocks.map(&.block_format.list_format.not_nil!.object_id).uniq!.size.should eq 1
    end
  end
end
