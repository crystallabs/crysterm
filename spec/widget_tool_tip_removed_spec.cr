require "./spec_helper"

include Crysterm

# A widget taken out of the tree under the pointer gets no `MouseLeave`; its
# tooltip, a widget of the window's own, goes down with it all the same.
describe "tooltip of a removed widget" do
  it "is hidden, whether the widget or a parent of it was removed" do
    s = headless_screen(40, 16)
    box = Widget::Box.new parent: s, top: 0, left: 0, width: 20, height: 5
    button = Widget::Button.new parent: box, top: 0, left: 0, width: 10, height: 1, content: "x"
    button.tool_tip = "tip"
    hover = -> do
      s.repaint
      {30, 1}.each do |x|
        s.dispatch_mouse ::Tput::Mouse::Event.new(:move, :none, x, 0, source: :test)
      end
      s.children.find(&.is_a?(Widget::ToolTip)).try(&.visible?)
    end
    shown = -> { s.children.find(&.is_a?(Widget::ToolTip)).try(&.visible?) }

    hover.call.should be_true
    box.remove button
    shown.call.should be_false

    box.append button
    hover.call.should be_true
    s.remove box
    shown.call.should be_false
  end
end
