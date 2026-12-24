require "./spec_helper"

# A fence's info string may hold characters a tag name cannot; the tags
# written for it stay tags.

describe "TextTags fence info string" do
  it "round-trips any info string" do
    ["c++", "c#", "rust,no_run", "objective-c", "text/x.y", "ruby title=\"a;b\"", "{.python}", "日本", "a!b", "!2b!"].each do |lang|
      block = Crysterm::TextBlock.new("x", Crysterm::TextCharFormat.new(code: true), Crysterm::TextBlockFormat.new(code_language: lang, quote_level: 1))
      back = Crysterm::TextTags.parse(Crysterm::TextTags.generate([block]))
      back.map(&.text).should eq ["x"]
      back[0].block_format.code_language.should eq lang
      back[0].block_format.quote_level.should eq 1
    end
  end

  it "writes no text a widget would show for the block's props" do
    doc = Crysterm::TextDocument.from_markdown("```c++\nint x;\n```")
    shown = String.build do |io|
      Crysterm::TextTags.each_token(doc.to_tags) { |kind, value, _| io << value if kind.text? }
    end
    shown.should eq "int x;"
  end

  it "keeps a malformed escape as written" do
    Crysterm::TextTags.parse("{!block;code-a!d800!}x")[0].block_format.code_language.should eq "a!d800!"
  end
end
