module Crysterm
  class Widget
    # module Interaction

    include Mixin::KeyBindings
    include Mixin::ActionShortcutHost
    include Mixin::SyntheticInput

    # `Mixin::SyntheticInput` backend: a widget-level synthetic key goes
    # straight to this widget's handlers, like a key the window routed to it —
    # no focus-chain walk, so it works on unfocused widgets too.
    private def synthesize_key(kp : ::Crysterm::Event::KeyPress) : Nil
      emit kp
    end

    property? interactive = false

    # Directs all subsequent mouse motion/release to this widget until the
    # button is released (Qt's `QWidget#grabMouse`, called from a press
    # handler) — the terminal counterpart is the window's `#capture_mouse`.
    # No-op while detached.
    def grab_mouse : Nil
      window?.try &.capture_mouse(self)
    end

    # Ends this widget's mouse grab (Qt's `QWidget#releaseMouse`). Only
    # releases a capture this widget itself holds, so it can't cut short
    # another widget's in-flight gesture.
    def release_mouse : Nil
      window?.try { |w| w.release_mouse if w.mouse_captor == self }
    end

    # Focuses this widget and routes keys to it ONLY — no bubbling up the
    # ancestor chain — until `#release_keyboard` (Qt's `QWidget#grabKeyboard`).
    # The window's `#always_propagated_keys` (Tab & co.) still bubble. Reading
    # widgets (`LineEdit`, `TextEdit`) grab automatically for the duration of
    # an active read. No-op while detached.
    def grab_keyboard : Nil
      window?.try do |w|
        focus
        w.grab_keys = true
      end
    end

    # Ends a keyboard grab (Qt's `QWidget#releaseKeyboard`). Only releases
    # while this widget holds focus (the keyboard routes to the focused widget,
    # so a non-focused widget has nothing to release).
    def release_keyboard : Nil
      window?.try { |w| w.grab_keys = false if focused? }
    end

    # Actions installed on this widget via `#add_action` (Qt's
    # `QWidget#actions`). Empty for the vast majority of widgets, so the list
    # is allocated lazily.
    def actions : Array(Action)
      @_actions ||= [] of Action
    end

    @_actions : Array(Action)?

    # Whether the attach/detach handlers that (un)install action shortcuts have
    # been wired (once, on the first `#add_action`).
    @_actions_wired = false

    # Installs *action* on this widget (Qt's `QWidget#addAction`): the action's
    # keyboard shortcut becomes active on the widget's window — gated on this
    # widget holding focus when the action's `shortcut_context` is
    # `Widget`/`WidgetWithChildren` — and follows the widget across
    # attach/detach. Unlike `Menu#add_action`/`ToolBar#add_action` this
    # *presents nothing*; it is the way to give any widget a shortcut-reachable
    # command. Idempotent; returns *action*.
    def add_action(action : Action) : Action
      acts = actions
      return action if acts.includes? action
      acts << action
      action.associate self
      wire_actions
      window?.try { |w| action.install_shortcut w, self }
      action
    end

    # Removes *action* (Qt's `QWidget#removeAction`): withdraws its shortcut
    # from the window and forgets it. No-op when not installed.
    def remove_action(action : Action) : Nil
      return unless @_actions.try &.delete(action)
      action.dissociate self
      window?.try { |w| action.uninstall_shortcut w, self }
    end

    # Wires the attach/detach lifecycle for installed actions — once, lazily,
    # so widgets that never carry actions don't pay for the handlers.
    private def wire_actions : Nil
      install_once _actions_wired do
        wire_action_shortcuts
      end
    end

    # Yields every action this widget owns: the ones `#add_action` installed
    # and, on a widget presenting actions, those it presents — a menu bar's
    # (descending into the submenus), a tool bar's. What `#find_action` and
    # `Mixin::Children#find_actions` search.
    def each_action(&block : Action ->) : Nil
      each_shortcut_action(&block)
    end

    # A plain widget's shortcut-owning actions are the ones `#add_action`
    # installed. Subclasses that also *present* actions (`ToolBar`, `MenuBar`)
    # override this and chain `super`.
    private def each_shortcut_action(&block : Action ->) : Nil
      @_actions.try &.each(&block)
    end

    # Is element clickable?
    property? clickable = false

    # Whether the widget is currently held down by an in-progress press gesture
    # (Qt's `QAbstractButton#isDown`; false for anything but a pressed button —
    # `AbstractButton` overrides). Consulted by focus bookkeeping so
    # click-to-focus mid-press doesn't clobber the pressed (`Selected`) state.
    def down? : Bool
      false
    end

    # Whether this widget should receive mouse events by default: it is
    # interactive, scrollable, draggable, explicitly `clickable?`, or already has
    # a mouse listener attached. Keying off the listeners means a plain `Box` that
    # gets an `Event::Click` handler starts receiving clicks without also being
    # marked `clickable: true`.
    def wants_mouse?
      clickable? || input? || keyable? || scrollable? || draggable? ||
        # A widget listening for drops is a drop target and must be hit-testable
        # so an in-flight drag can target it.
        has_handlers?(Crysterm::Event::DragEnter) ||
        has_handlers?(Crysterm::Event::DragOver) ||
        has_handlers?(Crysterm::Event::DragLeave) ||
        has_handlers?(Crysterm::Event::Drop) ||
        has_handlers?(Crysterm::Event::Click) ||
        has_handlers?(Crysterm::Event::Mouse) ||
        # Hover events subclass `Mouse` but are emitted/registered separately;
        # check explicitly or a widget with only hover handlers is never hit-tested.
        has_handlers?(Crysterm::Event::MouseEnter) ||
        has_handlers?(Crysterm::Event::MouseMove) ||
        has_handlers?(Crysterm::Event::MouseLeave)
    end

    # The ways a widget accepts keyboard focus (Qt's `Qt::FocusPolicy`).
    enum FocusPolicy
      # Does not accept focus.
      None
      # Accepts focus by Tab/Shift+Tab only.
      Tab
      # Accepts focus by clicking only (skipped by Tab navigation).
      Click
      # Accepts focus by both Tab and click (the interactive-widget default).
      Strong
      # `Strong`, plus the mouse wheel focuses it.
      Wheel

      # Whether Tab/Shift+Tab may land on a widget with this policy.
      def accepts_tab? : Bool
        tab? || strong? || wheel?
      end

      # Whether a click focuses a widget with this policy.
      def accepts_click? : Bool
        click? || strong? || wheel?
      end

      # Whether the mouse wheel focuses a widget with this policy.
      def accepts_wheel? : Bool
        wheel?
      end
    end

    # The explicitly-assigned focus policy, or `nil` while the widget still
    # runs on the legacy flags (`keys`/`input` + `focus_on_click`) it was
    # constructed with. Explicit assignment becomes authoritative.
    @focus_policy : FocusPolicy?

    # The ways this widget accepts keyboard focus (Qt's `QWidget#focusPolicy`).
    # Until a policy is set explicitly, it is derived from the legacy flags: a
    # key-enabled widget (`keys`/`input`/`keyable`) maps to `Strong` (or `Tab`
    # when `focus_on_click` is off), anything else to `None`.
    #
    # `focus_policy` / `#focus_policy=` are the **canonical** focus knob for new
    # code, mirroring Qt's single `focusPolicy` property; the constructor's
    # `keys:` / `input:` / `focus_on_click:` flags are the legacy inputs it is
    # derived from (and kept in sync by the setter), retained for compatibility.
    def focus_policy : FocusPolicy
      @focus_policy || begin
        if keyable? || keys? || input?
          focus_on_click? ? FocusPolicy::Strong : FocusPolicy::Tab
        else
          FocusPolicy::None
        end
      end
    end

    # Sets the focus policy (Qt's `QWidget#setFocusPolicy`), accepting a
    # `Symbol` shorthand (`w.focus_policy = :none`). Keeps the legacy flags in
    # sync: `None` de-registers the widget from keyboard input entirely, any
    # accepting policy key-enables it (and `Tab`-only turns click-to-focus
    # off). `Click` is honored by Tab navigation (skipped) and mouse focus;
    # wheel-focus is granted only by `Wheel`, per Qt.
    def focus_policy=(policy : FocusPolicy) : FocusPolicy
      @focus_policy = policy
      if policy.none?
        @keys = false
        @input = false
        @keyable = false
        window?.try &.unregister_keyable(self)
      else
        @keys = true
        @focus_on_click = policy.accepts_click?
        window?.try &.register_keyable(self)
      end
      policy
    end

    # Whether Tab/Shift+Tab navigation may land on this widget. Follows the
    # explicit `#focus_policy` when one was set (`Click` widgets are skipped);
    # otherwise the legacy behavior — every key-registered widget is a Tab
    # target.
    def accepts_tab_focus? : Bool
      @focus_policy.try(&.accepts_tab?) != false
    end

    # Whether a mouse wheel over this widget focuses it. With an explicit
    # `#focus_policy` this is Qt's rule — only `Wheel` grants it; the legacy
    # default (no explicit policy) keeps the historical behavior of wheel
    # focusing any click-focusable widget.
    def accepts_wheel_focus? : Bool
      if policy = @focus_policy
        policy.accepts_wheel?
      else
        focus_on_click? && keyable?
      end
    end

    # Whether this widget is a chrome "focus region" — a menu/tool/status bar
    # the window's region cycle (`F6`/`Shift+F6`, `Window#focus_region_next`)
    # can land on. Distinct from `#focus_policy`: region cycling deliberately
    # reaches `Click`-policy chrome that the Tab chain steps over. Off for
    # ordinary widgets; `MenuBar`/`ToolBar`/`StatusBar` turn it on in their
    # constructors (a `StatusBar` additionally only participates once it hosts
    # something focusable — see `Window#focus_region_next`).
    property? region_focusable = false

    # Can element receive keyboard input? (Managed internally; use `input` for user-side setting)
    property? keyable = false

    # Is element draggable?
    property? draggable = false

    property? focus_on_click = true

    property? vi_keys : Bool = false

    # Does it accept keyboard input?
    property? input = false

    # Whether the widget reacts to keyboard input (Qt's `QWidget#isEnabled`).
    # Derived from `#state`, which is single-valued: a widget is disabled exactly
    # while it is in `WidgetState::Disabled`.
    def enabled? : Bool
      !state.disabled?
    end

    # Is the widget disabled? While disabled it does not react to keyboard input
    # and Tab/Shift+Tab step over it.
    def disabled? : Bool
      state.disabled?
    end

    # Enables/disables the widget (Qt's `QWidget#setEnabled`), emitting
    # `Event::EnabledChanged` on a real change.
    #
    # Backed by `#state` rather than a flag of its own, so `Disabled` can't drift
    # out of sync with the state the renderer reads.

    # The state a disable displaced, so re-enabling can restore it — without
    # this, disabling then re-enabling a `Selected` list item silently cleared
    # its selection (enablement is folded into the single-valued
    # `WidgetState`). Only `Selected` is restored: `Focused`/`Hovered` are
    # transient (focus moved on, the pointer may be elsewhere), so they resolve
    # back to `Normal`.
    @state_before_disable : WidgetState? = nil

    def enabled=(value : Bool) : Bool
      return value if value == enabled?
      if value
        restored = @state_before_disable
        @state_before_disable = nil
        self.state = restored == WidgetState::Selected ? WidgetState::Selected : WidgetState::Normal
      else
        @state_before_disable = @state
        self.state = WidgetState::Disabled
      end
      emit ::Crysterm::Event::EnabledChanged, value
      value
    end

    # :ditto: — inverted (Qt has no `setDisabled` counterpart on the getter side,
    # but the setter exists).
    def disabled=(value : Bool) : Bool
      self.enabled = !value
      value
    end

    # Should widget react to some pre-defined keys in it?
    getter? keys : Bool = false

    # :ditto: — enabling at runtime also registers the widget for keyboard
    # dispatch with its window (construction-time `keys:` does this in
    # `Widget#initialize`; without it a later `keys = true` would silently
    # never receive a key).
    def keys=(value : Bool) : Bool
      @keys = value
      window?.try &.register_keyable self if value
      value
    end

    property? ignore_keys : Bool = false

    # property? clickable = false

    # Puts current widget in focus. No-op while detached.
    #
    # Safe to call before the first render: focus itself doesn't need laid-out
    # geometry, and the render that follows re-asserts the focused widget's
    # visibility and caret against the freshly laid-out boxes — so
    # "build, focus, exec" works without waiting for a frame.
    def focus
      # Re-`#focus`ing an already-focused widget is a no-op: focus events denote
      # a *change*, so `Event::FocusIn` is not re-fired — matching Qt, where
      # `setFocus()` on the already-focused widget sends no focus-in event.
      return if focused?
      window?.try &.focus self
    end

    # Drops keyboard focus from this widget (Qt's `QWidget#clearFocus`), handing
    # it to the most recent still-valid entry in the window's focus history — or
    # blurring outright when none remains. No-op unless this widget currently
    # holds focus, so it can't disturb an unrelated focused widget.
    def clear_focus : Nil
      return unless focused?
      window?.try &.rewind_focus
    end

    # Returns whether widget is currently in focus. `false` for a detached
    # widget, which is never the window's focused widget.
    @[AlwaysInline]
    def focused?
      window?.try(&.focused) == self
    end

    # Whether the pointer currently hovers this widget (its window's
    # `#hovered` is this widget). `false` for a detached widget, which is
    # never the window's hovered widget.
    @[AlwaysInline]
    def under_mouse? : Bool
      window?.try(&.hovered) == self
    end

    # Hover help text shown in a floating `Widget::ToolTip` while the pointer is
    # over this widget (Qt's `QWidget#toolTip`). `nil` means none.
    getter tool_tip : String?

    # The shared per-widget tooltip overlay, created lazily on first hover.
    @_tool_tip : Widget::ToolTip?
    # Whether the hover handlers have been installed (so re-setting the text
    # doesn't stack duplicate handlers).
    @_tool_tip_wired = false

    # Sets the hover help text. Setting a non-nil value makes the widget
    # mouse-hover-tracked (it begins receiving `Event::MouseEnter`/`MouseLeave`) and
    # shows/hides the tooltip automatically. Set `nil` to disable.
    def tool_tip=(text : String?)
      @tool_tip = text
      wire_tool_tip if text
      text
    end

    # Whether the absolute point (*x*, *y*) lies within this widget's
    # last-laid-out rectangle. Returns false before layout.
    def contains_point?(x : Int32, y : Int32) : Bool
      # Prefer the painted rectangle: it carries the margin shift,
      # enclosing-scroll offset and clipping, so a scrolled or clipped widget is
      # tested where it actually appears (and one painted to nothing is never
      # contained). Fall back to the computed rectangle only before the first
      # render; `aleft` may raise pre-layout, hence the rescue.
      if lp = lpos
        return lp.contains? x, y
      end
      l = aleft
      t = atop
      l <= x < l + awidth && t <= y < t + aheight
    rescue
      false
    end

    # Whether the absolute point (*x*, *y*) belongs to this widget's *grab
    # region* — the points that still interact while this widget is grabbing
    # input. Default is the widget's own rectangle; pop-ups owning extra area
    # (drop-downs, submenus) override this.
    def grab_contains?(x : Int32, y : Int32) : Bool
      contains_point? x, y
    end

    # Hides the shown tooltip. Qt's `QToolTip::hideText`. Does not clear
    # `#tool_tip`; the text stays and pops up again on the next hover.
    def hide_tool_tip
      @_tool_tip.try &.hide
      # Render the tooltip's OWN window, not the widget's: after a cross-window
      # reparent the tooltip may still live on the window it was created on, and
      # `Widget#hide` schedules no render itself — so the old surface would keep
      # showing the tooltip frame if we only re-rendered the widget's window.
      @_tool_tip.try &.window?.try &.update
    end

    private def wire_tool_tip : Nil
      install_once _tool_tip_wired do
        on(Crysterm::Event::MouseEnter) { |e| show_tool_tip e.x, e.y }
        on(Crysterm::Event::MouseLeave) { hide_tool_tip }
        # A hidden widget must not leave its tooltip lingering, nor one taken
        # out of the tree: neither gets a `MouseLeave`.
        on(Crysterm::Event::Hide) { hide_tool_tip }
        on(Crysterm::Event::Detached) { hide_tool_tip }
      end
    end

    # Text the status bar of the enclosing `Widget::MainWindow` shows while
    # the pointer is over this widget (Qt's `QWidget#statusTip`). `nil` or
    # empty means none. The tip is the widget's own: a child without one
    # does not borrow its parent's, as Qt's `QWidget::event` sends only the
    # widget's own `statusTip`.
    getter status_tip : String?

    # Whether the hover handlers of `#status_tip=` have been installed (so
    # re-setting the text doesn't stack duplicate handlers).
    @_status_tip_wired = false

    # Whether this widget's tip went out on the last enter and has not been
    # taken back yet: what the leave clears, even after the text was
    # changed or dropped in between.
    @_status_tip_sent = false

    # The widget that showed the tip (`#handles_status_tips?`), if any: what
    # the retraction must still reach once this widget has left its tree.
    @_status_tip_shown_by : Widget?

    # Sets the status tip. A non-nil value makes the widget mouse-hover-
    # tracked, as `#tool_tip=` does: entering it sends the text up the
    # parent chain as `Event::StatusTip` (`#send_status_tip`), and leaving
    # it, or the widget being hidden under the pointer, sends `""` (Qt sends
    # a `QStatusTipEvent` with the text on `QEvent::Enter` and an empty one
    # on `QEvent::Leave`). Set `nil` to disable.
    def status_tip=(text : String?)
      @status_tip = text
      wire_status_tip if text
      text
    end

    private def wire_status_tip : Nil
      install_once _status_tip_wired do
        on(Crysterm::Event::MouseEnter) do
          if (text = @status_tip) && !text.empty?
            @_status_tip_sent = true
            @_status_tip_shown_by = first_self_or_ancestor &.handles_status_tips?
            send_status_tip text
          end
        end
        on(Crysterm::Event::MouseLeave) { retract_status_tip }
        # A widget hidden, or taken out of the tree, under the pointer gets
        # no `MouseLeave`.
        on(Crysterm::Event::Hide) { retract_status_tip }
        on(Crysterm::Event::Detached) { retract_status_tip }
      end
    end

    # Sends `""` in place of a tip this widget sent on enter, once.
    private def retract_status_tip : Nil
      return unless @_status_tip_sent
      @_status_tip_sent = false
      shown_by = @_status_tip_shown_by
      @_status_tip_shown_by = nil
      send_status_tip ""
      # Out of the tree, the parent chain no longer leads there.
      shown_by.emit Crysterm::Event::StatusTip, "" if shown_by && !shown_by.covers?(self)
    end

    # Sends *text* as `Event::StatusTip` the way Qt sends a
    # `QStatusTipEvent`: to this widget first, then to each parent in turn,
    # until a widget that handles status tips (`#handles_status_tips?`, a
    # `Widget::MainWindow`) has had it — the event travels up to the
    # top-level unless something nearer takes it, as Qt's propagates until
    # accepted. `""` takes a tip down.
    def send_status_tip(text : String) : Nil
      w = self
      while w
        w.emit Crysterm::Event::StatusTip, text
        break if w.handles_status_tips?
        w = w.parent
      end
    end

    # Whether `Event::StatusTip` stops at this widget on its way up
    # (`#send_status_tip`), as Qt's stops at the widget that accepts it:
    # `false` but on `Widget::MainWindow`, which shows the tip.
    protected def handles_status_tips? : Bool
      false
    end

    # The GUI mouse-pointer shape requested while the pointer is over this widget
    # — e.g. `::Tput::MouseCursorShape::PointingHandCursor` for a clickable
    # widget. `nil` leaves the pointer unchanged.
    #
    # Honored only when `Window#mouse_cursor_shaping?` (the `mouse.cursor_shape`
    # config option, off by default) is on, and only on terminals supporting
    # OSC 22 (xterm-class); otherwise silently ignored. See
    # `::Tput::Output#mouse_cursor_shape`.
    getter mouse_cursor_shape : ::Tput::MouseCursorShape?

    # Whether the pointer-shape hover handlers have been installed (so re-setting
    # the shape doesn't stack duplicate handlers).
    @_mouse_cursor_shape_wired = false

    # Sets the hover mouse-pointer shape. A non-nil value makes the widget
    # mouse-hover-tracked: the GUI pointer takes *shape* on enter and reverts to
    # the terminal default on leave. `nil` stops requesting a shape
    # (already-installed handlers become no-ops; next leave restores default).
    def mouse_cursor_shape=(shape : ::Tput::MouseCursorShape?)
      @mouse_cursor_shape = shape
      wire_mouse_cursor_shape if shape
      shape
    end

    private def wire_mouse_cursor_shape : Nil
      install_once _mouse_cursor_shape_wired do
        on(Crysterm::Event::MouseEnter) do
          @mouse_cursor_shape.try { |shape| window?.try(&.mouse_cursor_shape=(shape)) }
        end
        on(Crysterm::Event::MouseLeave) { window?.try(&.mouse_cursor_shape=(nil)) }
        # If hidden while it owns the pointer shape, restore the default: no
        # `MouseLeave` fires for a widget that vanishes under the pointer.
        on(Crysterm::Event::Hide) do
          s = window?
          s.mouse_cursor_shape = nil if s && s.hovered == self
        end
      end
    end

    # Shows the tooltip (Qt's `QToolTip::showText`), creating it lazily on
    # first hover. Public for symmetry with `#hide_tool_tip`.
    def show_tool_tip(x : Int32, y : Int32) : Nil
      text = @tool_tip
      return unless text && !text.empty?
      return unless s = window?
      # A cross-window reparent strands the cached tooltip on the old window (it
      # is a *satellite* window child, not ours), so reusing it would pop the
      # tip up on the wrong surface at this window's coordinates. Drop the stale
      # tooltip and let the lazy-create below rebuild it on the current window.
      @_tool_tip = refresh_satellite(@_tool_tip)
      tip = (@_tool_tip ||= begin
        t = Widget::ToolTip.new window: s
        s.append t
        t
      end)
      # Offset by one cell so the label doesn't sit under the cursor itself.
      tip.show_at x + 1, y + 1, text
    end

    # Reads `@draggable` (declared by `property? draggable`, set by the
    # constructor) directly, so `Widget.new(draggable: true)` is reflected by
    # `draggable?`. A separate ivar the constructor never touches would leave it
    # reporting false.
    def draggable?
      @draggable
    end

    def draggable=(draggable : Bool) : Bool
      draggable ? enable_drag : disable_drag
    end

    # Whether a `#draggable?` source self-moves ("reposition", the default) or
    # stays put and hands a payload to a drop target instead ("transfer").
    # Qt has no direct analogue; consulted the first time `#draggable=` (via
    # the private `#enable_drag`) installs the drag handlers.
    enum DragMode
      Reposition
      Transfer
    end

    # Set this *before* `self.draggable = true` for a **data-transfer** source
    # — one that stays put and hands a payload to a drop target instead of
    # self-moving; fill `data` in your own `Event::DragStart` handler and react
    # in `Event::DragEnd`/`Event::Drop`.
    property drag_mode : DragMode = DragMode::Reposition

    # Grab offset captured at `DragStart`, so a reposition keeps the grabbed
    # point under the pointer rather than snapping the corner to it.
    @_drag_dx = 0
    @_drag_dy = 0

    # Whether the default reposition handlers have been installed (so toggling
    # `draggable` repeatedly doesn't stack duplicate handlers).
    @_drag_reposition_installed = false

    # Marks the widget as a drag source (Qt has no direct analogue). By
    # default also installs **reposition** behavior: while dragged (mouse or
    # keyboard) the widget follows the anchor by editing its own `left`/`top`
    # ("self-move", matching Blessed's `enableDrag`).
    #
    # With `#drag_mode` set to `Transfer` it instead stays put and hands a
    # payload to a drop target — fill `data` in your own `Event::DragStart`
    # handler and react in `Event::DragEnd`/`Event::Drop`.
    private def enable_drag : Bool
      @draggable = true

      if drag_mode.reposition?
        install_once _drag_reposition_installed do
          on(Crysterm::Event::DragStart) do |e|
            @_drag_dx, @_drag_dy = drag_grab_offset e.x, e.y
          end

          on(Crysterm::Event::Drag) do |e|
            drag_move_to e.x, e.y, @_drag_dx, @_drag_dy
          end
        end
      end

      @draggable
    end

    # Grab offset for a drag-to-move gesture: how far into the widget the
    # pointer grabbed it, so the replay keeps the grabbed point under the
    # pointer rather than snapping the corner to it.
    #
    # Measured against the margin-LESS origin: `aleft`/`atop` default to
    # `with_margin: true`, but `coords` shifts the drawn box outward by
    # the margin again — capturing the margin-inclusive origin here would
    # double-count `margin.left`/`margin.top`, jumping the widget right/down
    # by its own margin on the first motion. This also keeps the keyboard
    # `drag_nudge` re-sync (window_drag.cr) exact.
    #
    # `protected` so subclasses with a custom drag entry (`ColorDialog`,
    # `DockWidget`) capture the exact same offset the base reposition drag does.
    protected def drag_grab_offset(x : Int32, y : Int32) : Tuple(Int32, Int32)
      {x - aleft(with_margin: false), y - atop(with_margin: false)}
    end

    # Replays one drag motion: maps the absolute pointer (*x*, *y*) through the
    # grab offset (*dx*, *dy*, from `#drag_grab_offset`) onto
    # parent-content-relative `left`/`top`, clamped in-bounds, and moves the
    # widget there.
    #
    # The pointer is absolute cell coordinates, but `left`/`top` are relative
    # to the parent's content origin (`aleft = parent.aleft + parent.ileft +
    # left`). `drag_origin` is subtracted so a nested draggable widget tracks
    # the pointer instead of jumping by its parent's absolute position (for a
    # top-level widget with no insets, origin is (0, 0));
    # `drag_max_left`/`drag_max_top` clamp the result in-bounds.
    #
    # Both axes go through the coalescing `#move` primitive rather than
    # the two individual setters, so one drag-motion costs a single
    # `update` and a single `Move` emit instead of two of each.
    protected def drag_move_to(x : Int32, y : Int32, dx : Int32, dy : Int32) : Nil
      ox, oy = drag_origin
      move (x - dx - ox).clamp(0, drag_max_left),
        (y - dy - oy).clamp(0, drag_max_top)
    end

    # Absolute origin of this widget's `left`/`top` coordinate space — where
    # `left`/`top` of 0 maps to in absolute cells. For a nested widget that's the
    # parent's content corner (`parent.aleft + parent.ileft`); for a top-level
    # widget it's the window's content corner — `(window.ileft, window.itop)`,
    # since `aleft == window.ileft + left`. Used by the drag
    # handler to convert the pointer's absolute position into a parent-relative
    # `left`/`top`. `protected` so subclasses with a custom drag entry
    # (`ColorDialog`, `DockWidget`) reuse this exact origin math.
    protected def drag_origin : Tuple(Int32, Int32)
      if p = parent
        {p.aleft + p.ileft, p.atop + p.itop}
      else
        s = window
        {s.ileft, s.itop}
      end
    end

    # Largest `left`/`top` that keeps the widget within its parent (or window,
    # if parented directly to it).
    #
    # `left`/`top` are measured from the parent's content origin (`drag_origin`
    # = `parent.aleft + parent.ileft`), so the clamp must use the parent's inner
    # content extent — `awidth - ihorizontal` (`ihorizontal` = summed left+right inset, see
    # `widget_decoration`) — not the full `awidth`, or a nested widget could be
    # dragged past the parent's border by the inset amount. Same logic applies
    # when the parent is the window (mirrors `drag_origin`).
    protected def drag_max_left : Int32
      c = parent_or_window
      drag_max c.awidth, c.ihorizontal, awidth
    end

    protected def drag_max_top : Int32
      c = parent_or_window
      drag_max c.aheight, c.ivertical, aheight
    end

    # Largest in-bounds drag position along one axis: the container's inner
    # content extent (`extent - inset`) minus this widget's own extent, floored
    # at 0 so a widget larger than its container can't produce a negative bound.
    private def drag_max(container_extent, container_inset, own_extent) : Int32
      {container_extent - container_inset - own_extent, 0}.max
    end

    # Whether this widget self-moves while dragged (reposition behavior
    # installed). A transfer-only source (`#drag_mode` set to `Transfer`
    # before `#draggable=` was set) returns false, which the engine uses to
    # decide whether to float a drag "ghost".
    def drag_repositions? : Bool
      @_drag_reposition_installed
    end

    private def disable_drag : Bool
      @draggable = false
    end

    # :nodoc:
    # no-op in this place. `Mixin::TextEditing` (and `LineEdit`) override it
    # publicly — placing the caret is part of an editable widget's API. The
    # `rendered` parameter (see the overrides) is unused here.
    protected def _update_cursor(rendered = false)
    end
  end
end
