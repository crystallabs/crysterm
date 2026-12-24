require "./spec_helper"

private def tree_of_dirs(s, count, **opts)
  tree = Crysterm::Widget::Tree.new **opts, parent: s, top: 0, left: 0, width: 20, height: 5
  dirs = Array.new(count) { tree.add("dir").tap &.add("readme") }
  s.repaint
  {tree, dirs}
end

# A `Tree` re-flattens its rows on every structural change; the selection belongs
# to the nodes, not to the row texts or numbers.
describe "Tree selection across a rebuild" do
  it "announces only the current node's new row when other nodes read the same" do
    s = headless_screen(40, 12)
    tree, dirs = tree_of_dirs s, 20
    tree.current_index = 15
    seen = [] of Int32
    tree.on(Crysterm::Event::ItemSelected) { |e| seen << e.index }

    tree.expand dirs[3]
    seen.should eq [16]
    tree.selected_node.same?(dirs[15]).should be_true
  ensure
    s.try &.destroy
  end

  it "does not scroll the view when a node below the cursor expands" do
    s = headless_screen(40, 12)
    tree, dirs = tree_of_dirs s, 20
    tree.current_index = 15
    tree.current_index = 13
    top = tree.child_base

    tree.expand dirs[16]
    tree.child_base.should eq top
    tree.current_index.should eq 13
  ensure
    s.try &.destroy
  end

  it "keeps the multi-selection on its nodes" do
    s = headless_screen(40, 12)
    tree, dirs = tree_of_dirs s, 3,
      selection_mode: Crysterm::Mixin::ItemView::SelectionMode::MultiSelection
    tree.add_to_selection 1
    tree.add_to_selection 2

    tree.expand dirs[0]
    tree.selected_indices.to_a.sort.map { |i| tree.nodes[i].same? dirs[i - 1] }.should eq [true, true]
    tree.selected_indices.size.should eq 2

    dirs[0].add "another"
    tree.remove_node dirs[1]
    tree.selected_indices.to_a.should eq [3]
    tree.nodes[3].same?(dirs[2]).should be_true
  ensure
    s.try &.destroy
  end

  it "shows a node's new text" do
    s = headless_screen(40, 12)
    tree, dirs = tree_of_dirs s, 2
    tree.expand dirs[0]
    s.repaint

    dirs[0].text = "src"
    dirs[0].children[0].text = "main"
    s.repaint
    row_text(s, 0).should end_with " src"
    row_text(s, 1).should end_with " main"
    tree.current_text.should end_with " src"

    dirs[1].children[0].text = "hidden"
    tree.expand dirs[1]
    s.repaint
    row_text(s, 3).should end_with " hidden"
  ensure
    s.try &.destroy
  end

  it "drops the mark of a node a collapse hides" do
    s = headless_screen(40, 12)
    tree, dirs = tree_of_dirs s, 2,
      selection_mode: Crysterm::Mixin::ItemView::SelectionMode::MultiSelection
    tree.expand dirs[0]
    tree.add_to_selection 1
    tree.collapse dirs[0]
    tree.selected_indices.empty?.should be_true
  ensure
    s.try &.destroy
  end
end
