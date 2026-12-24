require "./spec_helper"

include Crysterm

# A drag event's handler may end the drag it is told about
# (`Window#drag_cancel`, or destroying the source): nothing follows the
# source's `DragEnd`, every `DragEnter` has its one `DragLeave`, and no ghost
# is left behind.

private def dc_mouse(s, action : ::Tput::Mouse::Action, x, y)
  s.dispatch_mouse ::Tput::Mouse::Event.new(action, ::Tput::Mouse::Button::Left, x, y, source: :test)
end

# A transfer source on the left, a drop target on the right, and the log of
# the events both saw.
private def dc_stage
  s = headless_screen(40, 20)
  src = Widget::Box.new parent: s, left: 0, top: 0, width: 6, height: 3
  src.drag_mode = :transfer
  src.draggable = true
  dst = Widget::Box.new parent: s, left: 20, top: 0, width: 10, height: 5
  log = [] of String
  src.on(Crysterm::Event::DragStart) { log << "start" }
  src.on(Crysterm::Event::DragEnd) { log << "end" }
  dst.on(Crysterm::Event::DragEnter) { log << "enter" }
  dst.on(Crysterm::Event::DragLeave) { log << "leave" }
  dst.on(Crysterm::Event::Drop) { log << "drop" }
  s.repaint
  {s, src, dst, log}
end

describe "cancelling a drag from its own events" do
  it "in DragStart refuses the drag" do
    s, src, _, log = dc_stage
    src.on(Crysterm::Event::DragStart) { |e| s.drag_cancel e.session }
    widgets = s.children.size
    dc_mouse s, :down, 1, 1
    dc_mouse s, :move, 22, 1
    s.dragging?.should be_false
    dc_mouse s, :up, 22, 1
    log.should eq %w[start end]
    s.children.size.should eq widgets
  end

  it "in Drag ends it before the target hears of it" do
    s, src, _, log = dc_stage
    src.on(Crysterm::Event::Drag) { |e| s.drag_cancel e.session if e.x == 25 }
    widgets = s.children.size
    dc_mouse s, :down, 1, 1
    dc_mouse s, :move, 2, 1
    dc_mouse s, :move, 25, 1
    log.should eq %w[start end]
    s.children.size.should eq widgets
  end

  it "by destroying the source in Drag" do
    s, src, _, log = dc_stage
    src.on(Crysterm::Event::Drag) { |e| src.destroy if e.x == 25 }
    dc_mouse s, :down, 1, 1
    dc_mouse s, :move, 25, 1
    log.should eq %w[start end]
    s.dragging?.should be_false
  end

  it "in DragEnter leaves the target once" do
    s, _, dst, log = dc_stage
    dst.on(Crysterm::Event::DragEnter) { |e| s.drag_cancel e.session }
    dc_mouse s, :down, 1, 1
    dc_mouse s, :move, 25, 1
    dc_mouse s, :move, 26, 1
    log.should eq %w[start enter leave end]
  end

  it "in DragLeave leaves the target once" do
    s, _, dst, log = dc_stage
    dst.on(Crysterm::Event::DragLeave) { |e| s.drag_cancel e.session }
    dc_mouse s, :down, 1, 1
    dc_mouse s, :move, 25, 1
    dc_mouse s, :move, 35, 1
    log.should eq %w[start enter leave end]
  end

  it "in the DragOver of a keyboard drop ends it once" do
    s, src, _, log = dc_stage
    dropping = false
    src.keys = true
    src.on(Crysterm::Event::DragOver) { |e| s.drag_cancel e.session if dropping }
    src.focus
    s.press ' '
    dropping = true
    s.press ' '
    log.should eq %w[start end]
  end

  it "in the DragOver of a two-click drop ends it once, without a click" do
    s, src, _, log = dc_stage
    s.drag_two_click = true
    clicks = 0
    src.on(Crysterm::Event::Click) { clicks += 1 }
    back = Widget::Box.new parent: s, left: 0, top: 0, width: 6, height: 3
    back.to_back
    dropping = false
    back.on(Crysterm::Event::DragOver) { |e| s.drag_cancel e.session if dropping }
    s.repaint
    dc_mouse s, :down, 1, 1
    dc_mouse s, :up, 1, 1
    dropping = true
    dc_mouse s, :down, 1, 1
    log.should eq %w[start end]
    clicks.should eq 0
  end
end
