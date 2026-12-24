require "./spec_helper"

# A table cell holds plain text, so its markup characters are escaped in a
# Markdown export and the cell reads back as it was.

private def cells(doc : Crysterm::TextDocument) : Array(Array(String))
  doc.blocks.select { |b| Crysterm::TextTable.data_row?(b.text) }.map { |b| Crysterm::TextTable.row_cells(b) }
end

describe "Markdown table cell text" do
  it "keeps markup characters that are text" do
    md = "| `*args` | `**kw*` | `_x_` |\n|---|---|---|\n| \\[a\\](b) | \\`c\\` | d\\\\e |\n| \\<b> | `a\\|b` | &amp;lt; |"
    doc = Crysterm::TextDocument.from_markdown(md)
    was = cells(doc)
    was[0].should eq ["*args", "**kw*", "_x_"]
    2.times do
      doc = Crysterm::TextDocument.from_markdown(doc.to_markdown)
      cells(doc).should eq was
    end
  end

  it "leaves a `_` inside a word and a `<` that opens nothing bare" do
    doc = Crysterm::TextDocument.from_markdown("| a |\n|---|\n| snake_case_x < 3 |")
    doc.to_markdown.should contain "| snake_case_x < 3 |"
  end

  it "reads a `<br>` as a space" do
    doc = Crysterm::TextDocument.from_markdown("| a |\n|---|\n| one<br>two<br/>three |")
    cells(doc)[1].should eq ["one two three"]
  end
end
