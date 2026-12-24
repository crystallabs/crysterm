require "./spec_helper"

describe "HTML table whose header has fewer cells than a row" do
  it "keeps the row's cells" do
    ["<tr><th colspan=2>H</th></tr>", "<tr><th>H</th></tr>"].each do |head|
      doc = Crysterm::TextDocument.from_html("<table>#{head}<tr><td>a</td><td>b</td></tr><tr><td>c</td></tr></table>")
      rows = doc.blocks.select { |b| Crysterm::TextTable.data_row?(b.text) }
      rows.map { |b| Crysterm::TextTable.row_cells(b) }.should eq [["H", ""], ["a", "b"], ["c", ""]]
    end
  end
end
