require "./spec_helper"

private def resolve(value, variables)
  Crysterm::CSS::Stylesheet.resolve_var value, variables
end

describe "CSS var() chains" do
  it "resolves a variable that names another through many steps" do
    variables = {} of String => String
    20.times { |i| variables["--v#{i}"] = "var(--v#{i + 1})" }
    variables["--v20"] = "red"
    resolve("1px solid var(--v0)", variables).should eq "1px solid red"
  end

  it "makes a value with a cycle empty" do
    resolve("var(--a)", {"--a" => "var(--a)"}).should eq ""
    resolve("1 var(--a)", {"--a" => "var(--b)", "--b" => "var(--a)"}).should eq ""
  end

  it "gives up on an expansion that doubles at every step" do
    variables = {} of String => String
    60.times { |i| variables["--v#{i}"] = "var(--v#{i + 1}) var(--v#{i + 1})" }
    variables["--v60"] = "red"
    resolve("var(--v0)", variables).should eq ""
  end
end
