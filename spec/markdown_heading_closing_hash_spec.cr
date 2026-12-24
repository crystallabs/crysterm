require "./spec_helper"

# A heading's text that ends in `#`s after a space keeps them through a
# Markdown export: written bare they would close the heading.

describe "Markdown export of a heading ending in `#`" do
  it "escapes a closing sequence that is text" do
    ["# a \\#", "## \\##", "- # a \\#\n- b"].each do |md|
      doc = Crysterm::TextDocument.from_markdown(md)
      doc.to_markdown.should eq md
    end
    doc = Crysterm::TextDocument.from_markdown("# a \\#")
    Crysterm::TextDocument.from_markdown(doc.to_markdown).to_plain_text.should eq "a #"
  end

  it "leaves a `#` that closes nothing" do
    ["# C#", "# a #b", "## # b"].each do |md|
      Crysterm::TextDocument.from_markdown(md).to_markdown.should eq md
    end
  end
end
