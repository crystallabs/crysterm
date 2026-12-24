require "./spec_helper"

describe "TextCursor#insert_markdown source lines" do
  it "leaves the document's own, which finding a line relies on" do
    doc = Crysterm::TextDocument.from_markdown("a\n\nb\n\nc\n\nd\n\ne\n\nf")
    doc.cursor(doc.blocks[3].position).insert_markdown("x\n\ny\n\nz\n\n")
    lines = doc.blocks.compact_map(&.source_line)
    lines.should eq lines.sort
    ["a", "b", "c"].each_with_index do |text, i|
      doc.blocks[doc.block_from_source_line(2 * i + 1).not_nil!].text.should eq text
    end
  end
end
