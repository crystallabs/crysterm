require "./spec_helper"

# A backtick fence's info string cannot hold a backtick; a tilde fence's can.

describe "Markdown export of a fence whose info string has a backtick" do
  it "writes a tilde fence" do
    ["~~~a`b\nx\n~~~", "~~~~`\n~~~\n~~~~", "```rb\n~~~\n```"].each do |md|
      doc = Crysterm::TextDocument.from_markdown(md)
      doc.to_markdown.should eq md
    end
  end
end
