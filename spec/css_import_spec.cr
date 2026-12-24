require "./spec_helper"
require "file_utils"

include Crysterm

# The rules of a sheet importing *file* (holding *content*) with *condition*
# after the file name.
private def imported(file, content, condition = "")
  dir = File.tempname("crysterm-import")
  Dir.mkdir_p dir
  begin
    File.write File.join(dir, file), content
    Crysterm::CSS::Stylesheet.parse(%(@import "#{file}" #{condition};\nBox { color: white; }), base_path: dir).rules
  ensure
    FileUtils.rm_rf dir
  end
end

describe "CSS @import" do
  it "applies a trailing media query to the imported rules only" do
    rules = imported("a.css", "Box { color: red; }", "(min-width: 100)")
    rules.size.should eq 2
    rules[0].media.not_nil!.matches?(80, 24, 256).should be_false
    rules[0].media.not_nil!.matches?(120, 24, 256).should be_true
    rules[1].media.should be_nil
  end

  it "puts the imported rules in the named layer" do
    rules = imported("a.css", "Box { color: red; }", "layer(base) screen")
    rules[0].layer_rank.should eq 0
    rules[0].media.not_nil!.matches?(80, 24, 256).should be_true
    rules[1].layer_rank.should eq Crysterm::CSS::UNLAYERED
    imported("a.css", "Box { color: red; }", "layer")[0].layer_rank.should eq 0
  end

  it "imports unconditionally without one" do
    imported("a.css", "Box { color: red; }")[0].media.should be_nil
  end

  it "translates an imported Qt stylesheet" do
    rules = imported("a.qss", "QPushButton { color: red; }")
    rules[0].selector.should eq ".Button"
  end
end
