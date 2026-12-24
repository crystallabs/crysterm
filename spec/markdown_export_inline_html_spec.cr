require "./spec_helper"

# An inline HTML tag imports as the text it is, so the exporter writes no
# backslash in it: each import would keep it as text and the next export
# escape it again.

describe "Markdown export of inline HTML tags" do
  it "writes a tag's attributes as they are, the text around them escaped" do
    md = %(a\\_b <img src="a_b.png?x=1&y=*2*"> c\\*d <a href='u_v'>t\\_u</a>)
    doc = Crysterm::TextDocument.from_markdown(md)
    doc.to_markdown.should eq md
    Crysterm::TextDocument.from_markdown(md).to_plain_text.should eq doc.to_plain_text
  end

  it "escapes a `<` that opens no tag's markup" do
    md = "1 < 2\\_3 <- a\\*b"
    Crysterm::TextDocument.from_markdown(md).to_markdown.should eq md
  end

  it "keeps text shaped like an autolink" do
    ["a vector<std::string> b", "mail <a@b.c> d", "see <https://x.io>"].each do |text|
      doc = Crysterm::TextDocument.new(text)
      back = Crysterm::TextDocument.from_markdown(doc.to_markdown)
      back.to_plain_text.should eq text
      back.blocks[0].fragments.none?(&.format.anchor?).should be_true
    end
  end
end
