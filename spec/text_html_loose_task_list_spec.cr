require "./spec_helper"

describe "HTML loose task list" do
  it "reads the checkbox inside an item's paragraph" do
    html = %(<ul><li><p><input type="checkbox" checked> a</p></li><li><p><input type="checkbox"> b</p></li></ul>)
    doc = Crysterm::TextDocument.from_html(html)
    doc.blocks.map(&.text).should eq ["a", "b"]
    doc.blocks.map(&.block_format.task?).should eq [true, true]
    doc.blocks.map(&.block_format.checked?).should eq [true, false]
  end

  it "takes a checkbox in a later paragraph for no marker" do
    doc = Crysterm::TextDocument.from_html(%(<ul><li><p>a</p><p><input type="checkbox"> b</p></li></ul>))
    doc.blocks[0].block_format.task?.should be_false
  end
end
