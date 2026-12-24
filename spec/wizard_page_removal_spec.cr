require "./spec_helper"

include Crysterm

private def wizard(pages)
  s = headless_screen(80, 24)
  wiz = Widget::Wizard.new parent: s, width: 40, height: 10
  boxes = pages.map { |title| Widget::Box.new.tap { |b| wiz.add_page title, b } }
  {wiz, boxes}
end

# A wizard forgets a page that leaves it, whatever the path, so navigation and
# the Finish label follow the pages that remain.
describe "Wizard page removal" do
  it "drops a destroyed page and finishes on the last remaining one" do
    wiz, boxes = wizard ["One", "Two"]
    wiz.next_button.content.should eq "Next"
    boxes[1].destroy
    wiz.count.should eq 1
    wiz.titles.should eq ["One"]
    wiz.next_button.content.should eq "Finish"
    done = 0
    wiz.on(Crysterm::Event::Completed) { done += 1 }
    wiz.advance
    done.should eq 1
  end

  it "shows the neighbor of a removed current page" do
    wiz, boxes = wizard ["One", "Two", "Three"]
    wiz.advance
    wiz.remove boxes[1]
    wiz.titles.should eq ["One", "Three"]
    wiz.current_index.should eq 1
    boxes[2].visible?.should be_true
  end

  it "moves a page added again instead of duplicating it" do
    wiz, boxes = wizard ["One", "Two"]
    wiz.add_page "One again", boxes[0]
    wiz.count.should eq 2
    wiz.titles.should eq ["Two", "One again"]
  end
end
