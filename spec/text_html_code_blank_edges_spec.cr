require "./spec_helper"

# Blank lines a code block starts or ends with go through HTML and back.

private def code_lines(doc : Crysterm::TextDocument) : Array(String)
  doc.blocks.select(&.block_format.code_block?).map(&.text)
end

describe "HTML code block with blank first and last lines" do
  it "keeps a fenced block's blank edges" do
    ["```\n\na\n```", "```\na\n\n```", "```rb\n\n\na\n\n\n```", "```\n\n\n```", "> ```\n>\n> a\n>\n> ```"].each do |md|
      doc = Crysterm::TextDocument.from_markdown(md)
      back = Crysterm::TextDocument.from_html(doc.to_html)
      code_lines(back).should eq code_lines(doc)
    end
  end

  it "keeps a blank first line of a block that is not all code" do
    fence = Crysterm::TextBlockFormat.new(code_language: "")
    blocks = ["", "a", ""].map { |t| Crysterm::TextBlock.new(t, block_format: fence) }
    html = Crysterm::TextDocumentFragment.new(blocks).to_html
    code_lines(Crysterm::TextDocument.from_html(html)).should eq ["", "a", ""]
  end

  it "takes a line break right after the tag, or closing the text, for none of its lines" do
    code_lines(Crysterm::TextDocument.from_html("<pre>\na\nb\n</pre>")).should eq ["a", "b"]
    code_lines(Crysterm::TextDocument.from_html("<pre><code>a\nb\n</code></pre>")).should eq ["a", "b"]
  end
end
