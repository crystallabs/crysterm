require "./spec_helper"

private def stops(body)
  Crysterm::CSS::Stylesheet.parse("@keyframes k { #{body} }").keyframes["k"]?.try &.[0][1]
end

describe "CSS @keyframes parsing" do
  it "ignores a stop that is not a percentage from 0 to 100" do
    parsed = stops("nan% { color: red } 50% { color: blue } inf% { color: red } 20% { color: yellow } -10%, 120% { color: red }")
    parsed.not_nil!.map(&.[0]).should eq [0.2, 0.5]
  end

  it "keeps a semicolon inside quotes and url()" do
    parsed = stops(%(0% { background-image: url("a;b.png"); content: ";"; color: red }))
    parsed.not_nil![0][1].should eq({"background-image" => %(url("a;b.png")), "content" => %(";"), "color" => "red"})
  end
end
