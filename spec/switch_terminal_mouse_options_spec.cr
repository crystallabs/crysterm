require "./spec_helper"

include Crysterm

describe "Window#switch_terminal" do
  it "carries the mouse policy, the pixel request and region navigation" do
    w = headless_screen(30, 5)
    policy = ->(_focused : Widget?) { false }
    w.enable_mouse pixels: :on
    w.mouse_policy = policy
    w.region_navigation = !w.region_navigation?
    navigation = w.region_navigation?

    w2 = w.switch_terminal "xterm"
    begin
      w2.mouse_policy.should eq policy
      w2.screen.@_mouse_pixels_wanted.should be_true
      w2.region_navigation?.should eq navigation
      # Input is not started, so the new device has not been asked for anything.
      w2.mouse_enabled?.should be_false
    ensure
      w2.destroy
    end
  end
end
