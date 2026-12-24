require "./spec_helper"

# The lines of an HTML block import raw, so the exporter writes them raw:
# markup characters unescaped, no hard-break backslashes, no blank lines put in.

private def round_trip(md : String) : Nil
  doc = Crysterm::TextDocument.from_markdown(md)
  exported = doc.to_markdown
  exported.should eq md
  Crysterm::TextDocument.from_markdown(exported).to_plain_text.should eq doc.to_plain_text
end

describe "Markdown export of HTML blocks" do
  it "writes the lines inside a block-level element as they are" do
    round_trip %(<p align="center">\n  <img src="a_b.png" alt="x & y">\n  <b>snake_case</b> [1] *not emphasis*\n</p>\n\ntail)
  end

  it "keeps a comment's blank lines and its text" do
    round_trip "<!-- a_b\n\n# not a heading\n\n* c\n-->\n\ntail \\*x\\*"
  end

  it "keeps a script never closed, to the end of the document" do
    round_trip "intro\n\n<script>\nx = a * b * c;\n\ny = [1]"
  end

  it "writes a block opened by a lone tag as it is" do
    round_trip "text\n\n<img src=\"a_b.png\">\nx_y & z\n\n# h"
  end

  it "keeps an HTML block in a quote and in a list item" do
    round_trip "> <div>\n> a_b *c*\n> d_e\n> </div>\n\ntail"
    round_trip "- <div>\n  a_b *c*\n  d_e\n  </div>\n- next"
  end

  it "ends the block where the element's kind ends it" do
    round_trip "<!-- one\n-->\n\n\\*x\\*\n\n<div>\na_b\n\n\\*y\\*"
  end

  it "keeps a `~~` of an HTML block's line" do
    doc = Crysterm::TextDocument.from_markdown("<div>\na ~~b~~ c\n</div>")
    doc.blocks[1].text.should eq "a ~~b~~ c"
  end

  it "escapes the text of a paragraph that a lone tag cannot interrupt" do
    round_trip "a\\\n<b>\\\nc\\*d\\*"
  end

  it "takes a code span of a tag for no HTML block" do
    round_trip "`<div>` a\\\nb \\*c\\*"
  end
end
