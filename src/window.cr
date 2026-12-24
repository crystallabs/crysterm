require "./macros"
require "./widget"

require "./mixin/children"

require "./screen"

require "./window_resize"
require "./window_interaction"
require "./window_mouse"
require "./window_drag"

require "./window_children"
require "./window_cursor"
require "./window_rendering"
require "./window_damage"
require "./window_drawing"
require "./window_overdraw"
require "./window_occlusion"
require "./window_focus"
require "./window_region_focus"
require "./window_rows"
require "./window_capture"
require "./window_connection"
require "./window_inline"
require "./window_prompt"

module Crysterm
  # The surface — the `QWindow` / top-level `QWidget` analogue. Owns the cell
  # buffer, widget-tree root, focus, damage, rendering, and its geometry within
  # its `Screen`. *Has-a* `Screen` (the physical tty/device) and delegates
  # device concerns — IO, `Tput`, color depth, draw caps, device cell size — to
  # it, so one app can drive multiple ttys.
  class Window
    include EventHandler
    include Mixin::Name
    include Mixin::Pos
    include Mixin::Children
    include Mixin::Instances

    # The physical terminal/device backing this surface (the `QScreen`).
    getter screen : Screen

    # Moves this surface onto a different physical device (`QWindow::setScreen()`).
    # Keeps the widget tree and cell content; re-enters the new terminal and
    # fully repaints. Notifies the owning `Application` so it emits
    # `ScreenRemoved`/`ScreenAdded`. No-op if already on *new_screen*.
    def screen=(new_screen : Screen) : Screen
      return new_screen if new_screen.same? @screen
      old = @screen

      # Sampled before any teardown, to be restored on the new device below.
      was_listening = @screen.listening?
      # Whether the old terminal shows this window, for a sibling to take it
      # over.
      shown = @visible && device_active_window?

      # Whether the new device is genuinely new — not already backing another
      # registered window. Must be computed *before* the swap, while `#screens`
      # still reflects this window on `old`.
      new_device = application.try { |app| !app.screens.includes?(new_screen) }

      # Tear down the old device's terminal when this was its last live window;
      # no later path would restore it. Mirrors `#disconnect`'s split: a sibling
      # window keeps the device alive, and is handed the terminal (repainted
      # over this window's frame, with its own cursor and title) rather than
      # this window's state outliving it on the shared terminal.
      if other_live_window_on_device?
        hand_over_device shown
        stale_window = nil
      else
        # The old device dies with this migration; its owned fds (spawned-
        # window IO) would otherwise leak, and the NEW device's
        # `detect_cell_geometry` below needs the CSS geometry anchor released
        # — see `#teardown_device_if_last` (shared with `#disconnect`).
        teardown_device_if_last
        stale_window = @window
      end
      # The spawned emulator window and the IO ownership belong to the OLD
      # device. Carried across, the stale emulator's eventual close would fire
      # `on_window_closed`, pass its `@window == win` guard, and disconnect
      # this window from its NEW, healthy device — with `@owns_io` still true,
      # even closing the new device's fds. Clear both BEFORE closing the stale
      # window, so its EOF-woken watcher fails the guard. (`#connect`
      # re-asserts ownership after this swap for IO it does own.)
      @window = nil
      @owns_io = false
      # Closing the rendezvous socket also ends the watcher fiber via EOF.
      # `nil` on the sibling path: the emulator still serves the siblings.
      stale_window.try &.close

      @screen = new_screen
      # A freshly-built device is still at its 1×1 construction default and
      # unprobed; size and probe it before rendering. Pinned axes are honored.
      new_screen.adopt_terminal_size
      # Pixel mouse (DEC 1016) and CSS `px` lengths read the cell geometry, and
      # a fresh `Screen` starts at 0. Must run before `start_input` below: the
      # fallback query is a synchronous read that would race the input fiber.
      # Skipped when adopting a device that already ran its live negotiation —
      # i.e. moving onto a shared device with a live sibling: the
      # re-probe would be redundant, its reply reads would race the sibling's
      # input fiber for the same bytes, and its query/cleanup writes would
      # paint over the sibling's frame.
      new_screen.reprobe_and_detect_geometry unless new_screen.probed?
      # An inline surface re-anchors at the NEW terminal's cursor row. Safe
      # here for the same no-input-fiber-yet reason — so skipped when the
      # adopted device's input fiber is already live: the synchronous
      # read would race it; the anchor keeps its row-0 fallback instead.
      capture_inline_anchor unless @alternate || new_screen.listening?
      # Re-enter + repaint invalidates descendants' memoized device. A hidden
      # window stays hidden on the new terminal, as a `QWindow` moved to
      # another screen does: `#show` enters it.
      enter if @visible
      realloc
      # Re-assert per-window terminal state on the new device: `enter` sends
      # the stored title only for the device's active window, and nothing else
      # pushes it here — without this a migration loses it until the next
      # `activate`.
      reassert_terminal_state
      application.try do |app|
        # Back-link the new device to the dispatcher so its input read fiber
        # routes here.
        new_screen.application = app
        app.emit ::Crysterm::Event::ScreenRemoved, old unless app.screens.includes? old
        app.emit ::Crysterm::Event::ScreenAdded, new_screen if new_device
      end
      start_input if was_listening
      update
      new_screen
    end

    # Device concerns delegated to this window's `Screen`. `width`/`height` are
    # the device size — a `Window` is full-screen, so its surface size *is*
    # its screen's size.
    delegate input, output, error,
      tput, draw_caps, color_count, detected_color_count, truecolor?,
      force_unicode?, full_unicode?, full_unicode_effective?,
      glyph_tier, glyph_octants?, vs16_widens?,
      width, height,
      cell_pixel_width, cell_pixel_height, to: @screen

    # `awidth`/`aheight` are aliases of `#width`/`#height` (the screen size),
    # widely used across the render/geometry hot path.
    def awidth : Int32
      width
    end

    # :ditto:
    def aheight : Int32
      height
    end

    # Device-side input-mode toggles. `#start_input` enables them;
    # `#restore_terminal` disables whatever was enabled.
    delegate enable_keyboard_protocol, disable_keyboard_protocol,
      enable_bracketed_paste, disable_bracketed_paste,
      enable_in_band_resize, disable_in_band_resize,
      enable_color_scheme_notifications, disable_color_scheme_notifications,
      keyboard_protocol_enabled?, bracketed_paste_enabled?,
      in_band_resize_enabled?, color_scheme_notifications_enabled?,
      to: @screen

    # Device-side mouse transport. The surface hit-test and the
    # `#disable_mouse` wrapper stay here; everything else delegates.
    delegate mouse_enabled?, mouse_cursor_shaping?, mouse_cursor_shaping,
      to: @screen

    # Explicit forwarder (not `delegate`): the splat-forwarding delegate def
    # loses the enum restriction, so `enable_mouse(pixels: :on)` symbol
    # autocasting would not compile through it. Also passes this window's
    # `#send_focus?` so focus-in/out reporting (DEC 1004) follows the property.
    def enable_mouse(pixels : PixelMouse = :auto)
      @mouse_pixels = pixels
      @screen.enable_mouse(pixels: pixels, focus: send_focus?)
    end

    # The pixel mode of the last `#enable_mouse`, which `#apply_mouse_policy`
    # turns the mouse back on with.
    @mouse_pixels : PixelMouse = PixelMouse::Auto

    # `delegate` can't forward assignment, so forward these explicitly.
    def mouse_cursor_shape=(shape : ::Tput::MouseCursorShape?)
      @screen.mouse_cursor_shape = shape
    end

    def mouse_cursor_shaping=(value : Bool)
      @screen.mouse_cursor_shaping = value
    end

    # :ditto:
    def mouse_cursor_shaping=(value : AutoToggle)
      @screen.mouse_cursor_shaping = value
    end

    # Device-side hardware-cursor control: raw `tput` shape/color/show-hide/
    # reset primitives and capability probes. The artificial cursor and the
    # hardware-vs-artificial decision read surface state, so they stay on the
    # surface and drive the hardware path through these.
    delegate hardware_cursor?, hardware_cursor_styling?, hardware_cursor_color?,
      to: @screen

    # The writing primitives reach the device only while this window drives
    # its terminal (`#drives_terminal?`) and shows on it (`#visible?`): a
    # disconnected or hidden window's cursor changes are recorded on its
    # `Cursor` and nowhere else, and `#enter` applies them on `#show`.
    {% for name in %w[reset_hardware_cursor_color show_hardware_cursor hide_hardware_cursor reset_hardware_cursor] %}
      # :ditto:
      def {{ name.id }} : Nil
        @screen.{{ name.id }} if presents_cursor?
      end
    {% end %}

    # :ditto:
    def apply_hardware_cursor_shape(shape : ::Tput::CursorShape, *, blink : Bool = false) : Nil
      @screen.apply_hardware_cursor_shape shape, blink: blink if presents_cursor?
    end

    # :ditto: (`delegate` can't forward assignment.)
    def hardware_cursor_color=(color : Int32)
      @screen.hardware_cursor_color = color if presents_cursor?
      color
    end

    # Whether the hardware-cursor primitives above may write to the device.
    private def presents_cursor? : Bool
      drives_terminal? && @visible
    end

    # Device-side OSC escape-sequence transport: OSC-52 clipboard, OSC 7 cwd,
    # OSC 9;4 progress.
    delegate copy, request_clipboard, copy_to_clipboard, report_cwd, progress,
      to: @screen

    # Setters forwarded explicitly (`delegate` doesn't accept assignment forms).
    # An explicit size assignment **pins** that axis on the device
    # (`Screen#width=`), so a later terminal resize no longer overwrites it —
    # the same semantics as passing `width:`/`height:` at construction.
    def width=(value : Int32)
      @screen.width = value
    end

    # :ditto:
    def height=(value : Int32)
      @screen.height = value
    end

    # Releases a pinned axis so it tracks the terminal size again — see
    # `Screen#unpin_width`/`#unpin_height`.
    delegate unpin_width, unpin_height, to: @screen

    def full_unicode=(value : Bool)
      @screen.full_unicode = value
    end

    def glyph_tier=(value : Glyphs::Tier)
      @screen.glyph_tier = value
      update if @renders > 0
      value
    end

    def glyph_octants=(value : Bool)
      @screen.glyph_octants = value
      update if @renders > 0
      value
    end

    def input=(value : IO)
      @screen.input = value
    end

    def output=(value : IO)
      @screen.output = value
    end

    def error=(value : IO)
      @screen.error = value
    end

    # Screen title, if/when applicable
    getter title : String? = nil

    # :ditto:
    #
    # The terminal's own title is saved before the first title and put back
    # when the window hands the terminal back (`#leave`, also on suspend):
    # `Tput#title=` and `Tput#restore_title`. The title is sent on any
    # terminal; one without titles ignores it.
    def title=(@title : String?)
      # The title is per-window terminal state: store it always, but write the
      # OSC 0 escape only while connected AND device-active — a background
      # window on a shared device must not retitle the terminal showing its
      # sibling, and a disconnected window's owned fds are closed (the write
      # would raise). `Application#activate`, `#connect` and the sibling
      # hand-back re-assert the stored title via `#reassert_terminal_state`.
      # A hidden window has handed the terminal back (`#hide`): its title,
      # sent by `#enter` on `#show`, must not retitle what is shown there
      # now, nor save a title its `#leave` already gave back.
      return unless @connected && @visible && device_active_window?
      if t = @title
        tput.title = t
      else
        # An explicit `nil` clears the terminal's title; terminals then show
        # their own default.
        tput.title = ""
      end
    end

    # Re-asserts this window's per-window terminal state — the hardware cursor
    # (DECSCUSR / OSC 12) and the OSC 0 title — on its device. The shared
    # re-assert used whenever this window (re)takes a terminal: on
    # `Application#activate`, on `#connect`'s reattach, on `#screen=`'s device
    # migration, and when a departing sibling hands the device back
    # (`#hand_over_device`). Writes via `tput` directly, so it
    # emits even before the caller's activation bookkeeping settles.
    def reassert_terminal_state : Nil
      apply_cursor
      return unless @visible
      if t = @title
        tput.title = t
      else
        # An untitled window shows the terminal's own title, not the one a
        # sibling that had the terminal before it left there.
        tput.restore_title
      end
    end

    # Rendering performance figures are not drawn by the window itself; add a
    # `Widget::FPS` to display them.

    # Optimization flags for rendering/drawing. Defaults to
    # `Config.render_optimization` (a static, user-tunable config value). Choosing
    # them dynamically per terminal (e.g. enabling BCE only where advertised) is a
    # possible enhancement, deferred: the flags are output-equivalent, so a wrong
    # static default costs performance, never correctness.
    Crystallabs::Helpers::Enums.enum_property optimization : OptimizationFlag = Config.render_optimization

    # What to do with "overflowing" (too large) widgets. `Overflow::Ignore`
    # (default) renders only the parts in view.
    Crystallabs::Helpers::Enums.enum_property overflow : Overflow = Config.window_overflow

    def initialize(
      input : IO? = nil,
      output : IO? = nil,
      error : IO? = nil,
      @title = @title,
      width : Int32? = nil,
      height : Int32? = nil,
      @border_junctions = @border_junctions,
      @junction_contrast = @junction_contrast,
      @always_propagated_keys = @always_propagated_keys,
      @always_propagated_chars = @always_propagated_chars,
      @propagate_keys = @propagate_keys,
      @default_quit_keys = @default_quit_keys,
      @tab_navigation = @tab_navigation,
      # Keyboard-ownership shorthand (see `#key_policy=`); applied after the
      # individual toggles above, so it wins when both are given.
      key_policy : Symbol? = nil,
      @cursor = @cursor,
      optimization : OptimizationFlag | Shorthands = @optimization,
      padding = nil,
      alternate : Bool = true,
      # Intent-named inverse of `alternate:` ↔ Qt's `showNormal` vs a full-screen
      # surface. `inline: true` runs the window inline in the normal buffer
      # (`@alternate = false`) instead of taking over the alternate screen. When
      # given, it wins over `alternate:` (the low-level knob it derives).
      inline : Bool = false,
      @auto_grow : Bool = false,
      @max_height : Int32? = nil,
      force_unicode : Bool = Config.screen_force_unicode,
      full_unicode : Bool = Config.screen_full_unicode,
      @resize_interval = @resize_interval,

      # `false` defers the live terminal probe (and the cell-geometry query it
      # gates) to the caller — `#switch_terminal` builds its replacement on a
      # tty whose previous reader could still swallow the reply bytes.
      probe : Bool = true,

      terminfo : Bool | Unibilium = true,

      # An already-built device may be passed directly (e.g. by `Application` or
      # a reattach). When omitted, one is built from the IO/terminfo args — the
      # "one app, one full-screen window on the default tty" convenience.
      screen : Screen? = nil,

      # Not needed for now; also avoids coupling to terminal specifics.
      # @term = ENV["TERM"]? || "{% if flag?(:windows) %}windows-ansi{% else %}xterm{% end %}"
      # @use_buffer = false,
    )
      # A `--crysterm-dump-config` the load-time `Crysterm.configure!` put off
      # until the application's options were registered: before the terminal
      # is touched, so the dump lands on a plain standard output.
      Config.dump_pending

      # `inline:` is the intent-named inverse of `alternate:`; when set it wins.
      @alternate = inline ? false : alternate

      # An auto-grow region starts one row tall and pinned, so the first render
      # only ever *adds* rows and never erases real terminal content.
      height = 1 if @auto_grow

      # Build (or adopt) the physical device — owns IO, `Tput`, `draw_caps`,
      # color depth, and cell size, all delegated back to this window.
      @screen = screen || Screen.new(
        input: input || Screen.default_input,
        output: output || Screen.default_output,
        error: error || Screen.default_error,
        force_unicode: force_unicode,
        full_unicode: full_unicode,
        width: width,
        height: height,
        terminfo: terminfo,
      )

      self.optimization = optimization
      padding.try { |pad| @padding = Padding.from(pad) }
      # A *title* is sent by `#enter` below, once the terminal is taken over.
      key_policy.try { |p| self.key_policy = p }

      @_resize_loop_fiber = spawn(name: "resize_loop") { resize_loop }

      handle ::Crysterm::Event::Attached
      handle ::Crysterm::Event::Detached
      handle ::Crysterm::Event::Destroy
      handle ::Crysterm::Event::Resize
      handle ::Crysterm::Event::DeviceResize

      emit ::Crysterm::Event::Attached, self

      register_instance

      # Only a device that has not yet run its live negotiation is probed
      # here. A device adopted via `screen:` that was already probed by its
      # first window's constructor must not be re-probed: the result is already
      # known, and on a device whose input fiber is live the probe's
      # synchronous reply reads would race that fiber for the same bytes —
      # replies stolen by the parked reader arrive as garbage key events while
      # the probe times out into degraded capabilities, and the probe's
      # query/cleanup writes paint over the sibling's frame. `listening?` also
      # covers the unprobed-but-live edge (first window built with
      # `probe: false`, input started): a reader already parked in a blocking
      # read on the fd would swallow reply bytes even if cooperatively
      # stopped, so skipping is the only sound choice there too. Computed once
      # so `probe` and `detect_cell_geometry` (below) stay paired.
      probe_device = probe && !@screen.probed? && !@screen.listening?

      # Must run after `register_instance` (an interrupted probe needs this screen registered
      # for `at_exit` to cook the tty back) and before `_listen_keys` (the probe
      # round-trips queries in raw mode and would race the input fiber for reply
      # bytes). No-op on a non-tty.
      @screen.probe if probe_device

      # `report_cursor` reads `@input` synchronously, so the anchor must be
      # captured before `_listen_keys` spawns the input fiber — and never on a
      # device whose input fiber is already live (a sibling's reader would race
      # it for the reply; the anchor keeps its row-0 fallback instead).
      capture_inline_anchor unless @alternate || @screen.listening?

      # In `connect`, not `enter`/`leave`: input listening belongs to the
      # *connection* lifecycle — the fiber is spawned once per connect and must
      # follow the synchronous `@input` reads above (`report_cursor`,
      # `capture_inline_anchor`) before it takes over the fd. `enter`/`leave` only
      # toggle the alt buffer and can cycle on suspend/resume while the connection
      # (and its listener) persist.
      _listen_keys

      enter # Full-screen (alt) or inline, per `@alternate`.

      # After `enter`, so the terminal background/palette probe the
      # `"terminal"` theme reads can complete.
      CSS.ensure_theme self
      # Apply the configured startup stylesheet over the theme, unless the app
      # already set one in code.
      apply_config_stylesheet
      # Seed CSS unit→cell divisors and cell aspect ratio before the first
      # restyle resolves unit'd geometry: config first (can pin the ratio),
      # then the terminal's measured cell size (won't override a pinned ratio).
      CSS::Length.apply_config
      # Deferred along with the probe (and gated with it): the fallback
      # cell-size query is a synchronous read the tty's previous reader could
      # swallow, and an already-probed shared device detected its geometry
      # when its first window was constructed.
      @screen.detect_cell_geometry if probe_device
      restyle

      # The loop doesn't render until the first `#update`, so spawning here is fine.
      @_render_loop_fiber = spawn render_loop
    end

    def handle_attached(e)
      # Adopt the size from this window's device. Skipped when the size was
      # pinned explicitly at construction (headless / fixed-size).
      @screen.adopt_terminal_size

      # Resize events are pushed to screens, not pulled, to keep components
      # loosely coupled.
      @_resize_handler = subscribe_global_resize
    end

    def handle_detached(e)
      @_resize_handler.try &.off
      # Must be nil'd, so a later reattach resubscribes instead of keeping a
      # dangling handle.
      @_resize_handler = nil

      # NOTE Per-screen teardown only — does NOT cascade-destroy other
      # `Screen.instances`; each screen has an independent lifecycle.
    end

    # Destroys this `Window`.
    def handle_destroy(e)
      handle_detached(e)
    end

    # The device reported a new size: resize the `Screen` to it, then run the
    # ordinary resize reaction by emitting the parameterless `Event::Resize` on
    # self (which `#handle_resize` picks up and fans out to descendants).
    def handle_device_resize(e)
      # A pinned axis ignores the terminal's reported size; only unpinned axes
      # follow it (an inline window pins height, tracks width).
      @screen.resize(e.size.width, e.size.height)
      emit ::Crysterm::Event::Resize
    end

    def handle_resize(e)
      # Keep an inline region on-screen if the terminal shrank: clamp the anchor
      # so `offset + aheight` still fits. Best-effort — a precise re-anchor would
      # need a fresh `report_cursor`, which can't run while the input loop is
      # live.
      unless @alternate
        max_off = tput.screen.height - aheight
        self.render_row_offset = render_row_offset.clamp(0, max_off < 0 ? 0 : max_off)
      end

      realloc
      # On a device shared by several windows, only the device-active window
      # repaints — otherwise the last-created sibling would paint over the
      # activated one while input still routed to it. A non-active window's
      # buffers are reallocated above; it fully repaints on `activate`.
      update if device_active_window?

      # For children (`Widget`s): the same path a `set_geometry` resize takes,
      # so each widget's content is reflowed to the new width before its
      # `Event::Resize` handlers run — a handler reading `wrapped_lines` on a
      # terminal resize sees the new layout, not the previous width's.
      each_descendant(&.emit_resize)
    end

    # Whether this window is the one currently shown on its device
    # (`#device_top_window`), or no window is.
    private def device_active_window? : Bool
      top = device_top_window
      top.nil? || top.same?(self)
    end

    # The window shown on this window's device, as Qt has one active window
    # per screen: the `Application`'s most-recently added/activated visible
    # window for this `Screen`, or, for a window not registered with an
    # application, the last created visible, connected one of the windows
    # on the device not registered either.
    private def device_top_window : Window?
      if (app = application) && app.windows.includes?(self)
        return app.active_window_for(@screen)
      end
      Window.instances.reverse_each do |w|
        next unless w.visible? && w.connected? && w.screen.same?(@screen)
        return w unless (a = w.application) && a.windows.includes?(w)
      end
      nil
    end

    # The `Application` this window is being driven by, if any. Set when the
    # window is run via `Application#exec` (or added to an app).
    #
    # The setter is `protected`: the back-link must stay in step with
    # `Application#windows`, so it is written only by `Application#add`.
    getter application : Application? = nil
    protected setter application

    # Opens a real terminal emulator window and returns a `Window` driving it.
    #
    # With `into:` nil, a brand-new `Window` is created. Pass an existing
    # (typically disconnected) `Window` as `into:` to re-display it in a fresh
    # window — its widget tree and content are preserved and repainted at the
    # new window's size.
    #
    # `launcher` may be a `Terminal::Launcher`, a backend name (e.g. "kitty",
    # "tmux"), or nil to auto-detect (honoring `$TERMINAL`).
    #
    # `cols`/`rows` default to the launching process's own terminal size (the
    # window opens as big as the one it was launched from), or 80×24 when the
    # launcher has no tty; pass explicit values to pin either axis.
    #
    # `frame` (`{x, y, width, height}`, as `#frame_geometry` gives it) puts
    # the new window there and sizes it so, decorations included ↔
    # `QWindow::setFramePosition` before `show` (Qt sizes the client area
    # alone, with `resize`), where the launcher can place its windows
    # (Terminal.app, iTerm2 and Ghostty on macOS,
    # `Terminal.frame_geometry_refusal`; Ghostty sizes a window in whole
    # cells, to the nearest); elsewhere it is ignored and the window
    # manager places the window.
    #
    # Pass `start_input: true` to start reading input immediately, so a single
    # spawned window is interactive without a separate `#start_input`/`#exec`
    # call (the caller still has to keep the process alive, e.g. with `sleep`).
    # A reattached screen restores whatever listening state it had before
    # disconnecting.
    def self.open(*, launcher : Terminal::Launcher | String? = nil,
                  cols : Int32? = nil, rows : Int32? = nil,
                  title : String? = nil, env : Process::Env = nil,
                  start_input : Bool = false, into : Window? = nil,
                  frame : Terminal::Frame? = nil) : Window
      win = Terminal.spawn_window(launcher: launcher, cols: cols, rows: rows,
        title: title, env: env, frame: frame)

      if window = into
        window.connect win.input, win.output, win
        # Re-displayed: a window `#hide`n before stays hidden on `#connect`.
        window.show
      else
        window = new(input: win.input, output: win.output, title: title)
        window.adopt_window win
      end

      window.start_input if start_input
      window.emit Crysterm::Event::WindowOpened, window
      window
    end

    # This window's frame on the desktop, `{x, y, width, height}`, read from
    # the emulator that opened it (`Window.open`) ↔ `QWindow::frameGeometry`;
    # nil where it cannot be read: a window not opened by `Window.open` (the
    # terminal the program started in), a launcher that cannot report it
    # (`#frame_geometry_supported?`), or a window already gone. Runs
    # `osascript` where supported (100-300 ms, nil after
    # `Terminal::FRAME_READ_TIMEOUT` when the emulator does not answer), so
    # ask at close or off the render fiber, not per frame.
    def frame_geometry : Terminal::Frame?
      window.try &.frame_geometry
    end

    # Whether `#frame_geometry` can answer for this window: it was opened by
    # `Window.open` through a launcher that reads frames back.
    def frame_geometry_supported? : Bool
      window.try(&.launcher).try(&.frame_geometry_supported?) || false
    end

    # Whether `Window.open` through *launcher* (a `Terminal::Launcher`, a
    # backend name, or nil to auto-detect as `Window.open` does) can place
    # the windows it opens and read their frames back
    # (`Terminal.frame_geometry_refusal` says why not).
    def self.frame_geometry_supported?(launcher : Terminal::Launcher | String? = nil) : Bool
      Terminal.frame_geometry_refusal(launcher).nil?
    end

    # Convenience: open *window_count* emulator windows, yield them all to the
    # block to build (cross-window wiring needs no forward-declared locals —
    # every window exists when the block runs), then render and start input on
    # them all, then block. A `q` / `Ctrl-Q` in any window — or closing any
    # window — tears that one down; the call returns (and the process exits)
    # once the last window is gone.
    #
    # ```
    # Window.run(window_count: 2) do |wins|
    #   sender, receiver = wins[0], wins[1]
    #   # ... build both; they can reference each other freely ...
    # end
    # ```
    #
    # For a single in-process window, see the simpler `Crysterm.run`.
    #
    # The windows are run through `Application.exec_all`, which owns quit for
    # them.
    def self.run(*, window_count : Int32, launcher : Terminal::Launcher | String? = nil,
                 cols : Int32? = nil, rows : Int32? = nil, env : Process::Env = nil,
                 & : Array(Window) -> _) : Nil
      wins = (0...window_count).map do |i|
        open(launcher: launcher, cols: cols, rows: rows,
          title: "Window #{i + 1}", env: env)
      end
      yield wins
      Application.exec_all wins
    end

    # The application this window runs under — its own, once an
    # `Application#add` adopted it, else the global one (created when
    # none exists yet): what `#exec` and `#quit` drive, and where anything
    # subscribing on the window's behalf (`MainWindow#report_handler_errors`)
    # subscribes. With an application of your own, add the window to it
    # before asking.
    def exec_application : Application
      application || Application.global
    end

    # Renders this window and runs the main loop (the `QApplication::exec()`
    # analogue). Delegates to the current application, creating one if none
    # exists, so a single-window program stays the one-liner
    # `Window.new(...).exec`. Blocks until `#quit` (a plain `q` by default),
    # returning the status passed to it.
    def exec : Int32
      exec_application.exec self
    end

    # Quits the application this window is driven by (creating/using the global
    # one when never registered) — the canonical way for a handler to end the
    # program, in preference to a bare `exit`: it emits `Event::AboutToQuit`
    # (a save-state hook) and tears every window down before exiting, where
    # `exit` hard-exits behind the toolkit's back (no handlers run; only the
    # `at_exit` net restores the terminal). Makes `#exec` return *status*.
    # See `Application#quit`.
    def quit(status : Int32 = 0) : Nil
      exec_application.quit status
    end

    # Brings this window to the front of its device and makes it the app-active
    # surface ↔ `QWindow::requestActivate`. Delegates to the driving application
    # (the global one when never registered), so a window can raise itself
    # without the caller reaching for `Application#activate`. Returns `self`.
    #
    # (No `#raise` alias: an instance method named `raise` would shadow
    # Crystal's `raise` inside `Window`'s own code — `activate` is the safe
    # spelling of Qt's window raise here.)
    def activate : self
      (application || Application.global).activate self
      self
    end

    # Writes the current screen to the files named by `CRYSTERM_SHOT` (a still
    # PNG), `CRYSTERM_DUMP` (a text `#dump` golden), and `CRYSTERM_ANIM` (an
    # APNG, tuned by `CRYSTERM_ANIM_SECS` / `CRYSTERM_ANIM_FPS`), making every
    # Crysterm program self-capturable headlessly. Renders one frame, writes the
    # requested artifacts, and returns `true` so `exec` skips the interactive
    # loop; returns `false` when no capture var is set.
    #
    # :nodoc:
    protected def run_env_capture : Bool
      shot = Config.window_shot.presence
      dump_dest = Config.window_dump.presence
      anim = Config.window_anim.presence
      return false unless shot || dump_dest || anim

      repaint

      capture path: shot if shot
      dump path: dump_dest if dump_dest
      if anim
        secs = Config.window_anim_secs
        # `CRYSTERM_ANIM_FPS` parses with `.to_i?`, so `0`/negative gets
        # through; floor it so a misconfigured env var can't crash the capture.
        fps = Config.window_anim_fps
        fps = 1 if fps < 1
        capture path: anim, format: "apng", duration: secs.seconds, fps: fps, loops: 0
      end

      true
    end

    # Whether this window currently owns its terminal presentation (alternate
    # buffer / inline region) — the surface-level `QWindow::isVisible`.
    # Windows enter their presentation during construction, hence `true`;
    # `#hide`/`#show` flip it.
    getter? visible : Bool = true

    # Takes (back) the terminal presentation and repaints — Qt's
    # `QWindow::show`. No-op while already visible. The terminal-level
    # primitive underneath is `#enter`.
    #
    # Under an `Application`, the window comes up on top of any sibling
    # sharing its terminal and is made active (`Application#activate`), as
    # a top-level window shown in Qt is mapped on top.
    def show : Nil
      return if @visible
      @visible = true
      enter
      damage_force_full
      if (app = application) && app.windows.includes?(self)
        app.activate self
      else
        invalidate_region 0, awidth, 0, aheight
        update
      end
    end

    # Releases the terminal presentation (restores the normal buffer /
    # tears down the inline region) — Qt's `QWindow::hide`. No-op while
    # already hidden. The terminal-level primitive underneath is `#leave`.
    #
    # A visible sibling sharing the terminal keeps it instead: the window's
    # frame is cleared away, and the sibling below takes the terminal and the
    # input, repainted whole, if this window was the one shown.
    def hide : Nil
      return unless @visible
      shown = device_active_window?
      @visible = false
      sibling = device_top_window
      if sibling && sibling.connected?
        return unless shown
        release_cursor
        clear_device
        if (app = application) && app.windows.includes?(sibling)
          app.activate sibling
        else
          sibling.present_over nil
        end
      else
        leave
      end
    end

    # :nodoc: Clears the whole terminal of a full-screen window while it is
    # connected, pictures painted outside the cell buffer included (`ED 2`),
    # for `#hide` and `Application#activate` handing a terminal shared by
    # several windows from one to another.
    def clear_device : Nil
      return unless @connected && @alternate
      note_overdraw_all
      tput.clear
    end

    # :nodoc: Repaints this window whole over what *shown* (the window the
    # terminal showed until now, if another one) left on a terminal they
    # share, with this window's cursor and title: for `Application#activate`
    # and a shown window departing the terminal (`#disconnect`, `#screen=`).
    def present_over(shown : Window?) : Nil
      # What *shown* left on the terminal goes first: the full re-emission
      # below writes every cell, but not over pictures a terminal keeps apart
      # from its cells (kitty's images), which would stay on top.
      clear_device unless shown.nil? || shown.same?(self)
      # A device resize while this window was non-active may not have reached
      # it yet (its debounced resize loop can still be pending); compositing
      # into stale-sized buffers would clip the frame to the old rows/columns.
      # Realloc defensively when the buffer no longer matches the device size.
      realloc unless buffers_match_device?
      # The frame diff runs against this window's PRIVATE `@flushed_lines` (what THIS
      # window last sent), but the terminal may currently show a sibling sharing
      # the device — an unchanged frame would emit zero bytes and the raise would
      # be invisible. Poison the old-frame buffer to force a full re-emit.
      invalidate_region 0, awidth, 0, aheight
      # Re-assert per-window terminal state (hardware cursor, OSC title) a
      # sibling may have overwritten on the shared device — both are pushed
      # only on (re)takeover, so without this the raised window keeps running
      # under the sibling's cursor and title indefinitely.
      reassert_terminal_state
      update
    end

    # Property spelling of `#show`/`#hide` — Qt's `setVisible`.
    def visible=(value : Bool) : Bool
      value ? show : hide
      value
    end

    # The window's size in cells ↔ `QWindow::size`.
    def size : Size
      Size.new awidth, aheight
    end

    # The window's rectangle in device cells (origin 0,0) ↔
    # `QWindow::geometry`.
    def geometry : Rectangle
      Rectangle.of_edges 0, 0, awidth, aheight
    end

    # A short, human-readable identification for logs and debugging: class,
    # `#name` (falling back to the window `#title`) and the surface size —
    # e.g. `Window "main" 80x24`. A `Window` has no `uid`; its identity in a
    # multi-window app is its name/title.
    def to_s(io : IO) : Nil
      io << "Window"
      label = @name.presence || @title.presence
      label && (io << ' ' << label.inspect)
      io << ' ' << awidth << 'x' << aheight
    end

    # :ditto:
    def inspect(io : IO) : Nil
      io << "#<"
      to_s io
      io << '>'
    end

    def enter
      # Always: `#leave` gave the terminal its own cursor back (`#release_cursor`),
      # and a change made while hidden reached only the `Cursor`.
      apply_cursor

      {% if flag? :windows %}
        `cls`
      {% end %}

      # Full-screen mode takes over the terminal via the alternate buffer and
      # owns the whole screen; inline mode stays in the normal buffer and only
      # reserves/anchors its own `height`-row region.
      # Whether this `enter` is the one switching the device to the alternate
      # screen — not a sibling window's `enter` on a device already there.
      fresh_alternate = @alternate && !tput.is_alt
      tput.alternate_buffer if @alternate
      # The alternate screen comes up blank, pictures painted outside the cell
      # buffer gone with what they held (as after a clear: `#wiped?`), as on
      # `#show` after `#hide`.
      note_overdraw_all if fresh_alternate
      # The title after the switch: the terminal's own title is saved before
      # this window's is set (`Tput#title=`), and a terminfo `smcup` that
      # saves the title as well (`CSI 22 t`) must not save this window's, or
      # leaving would put the window's title back in place of the terminal's.
      # Again on every enter, as on `#show` after `#hide` (a resume after a
      # suspend is `Tput#resume`'s, which sets the title again itself).
      @title.try { |t| tput.title = t } if device_active_window?
      # The VS16 width is measured again on the alternate screen just entered:
      # the answer can differ from the normal buffer's (iTerm2 advances two
      # columns for a VS16 cluster on the normal buffer, one on the alternate
      # screen), and the device probe ran there, before the choice. An inline
      # window draws in the normal buffer the probe measured in, so it needs
      # no second look. The measurement's cleanup erases from the cursor to
      # the end of the display, so only on a screen nothing is drawn on yet —
      # the one just switched, never a sibling's — and, a synchronous read,
      # only while no input fiber could race it.
      @screen.measure_vs16_width if fresh_alternate && !@screen.listening?
      tput.enable_keypad
      tput.set_scroll_region(0, aheight - 1) if @alternate
      # Hide the terminal's own cursor for the setup/first paint (the per-frame
      # cursor bracket in `#draw` re-shows it when appropriate). This must be
      # the HARDWARE hide, not `hide_cursor`: the latter dispatches on the
      # active cursor and, on the artificial branch, records `hidden = true` —
      # clobbering a visibility the app (or a focused input's `_read_input`)
      # already established before `exec`, so an artificial cursor would enter
      # the first frame invisible. Mirrors `#leave`, which pairs `show_cursor`
      # with a direct `show_hardware_cursor` for the same reason.
      hide_hardware_cursor
      if @alternate
        tput.cursor_pos 0, 0
      else
        enter_inline
      end
      tput.enable_acs

      alloc
    end

    def leave
      # Inline mode never entered the alt buffer; tear its region down instead.
      return leave_inline unless @alternate

      # (Full-screen path.) Assumes `enter` activated alt mode.
      return unless tput.is_alt

      tput.disable_keypad

      if (tput.scroll_top != 0) || (tput.scroll_bottom != aheight - 1)
        tput.set_scroll_region(0, tput.screen.height - 1)
      end

      # Order matters and is deliberate: showing the cursor (the DECTCEM
      # `\e[?25h`) MUST run before `alloc`, whose tail emits the screen clear
      # (`tput.clear`, `\e[2J`) when this window owns the device. On the Linux
      # VT console, clearing first and only then re-showing the cursor leaves
      # the cursor hidden after the return to the normal buffer below —
      # show-then-clear is the order that reliably restores it there
      # (xterm-family terminals tolerate either). Do not reorder these two lines.
      #
      # The hardware cursor directly, on the device: `apply_cursor`'s artificial
      # branch emits civis, `tput.reset_cursor` below resets only shape/color,
      # not DECTCEM, and the tty must not be left cursorless. Not `show_cursor`,
      # which would record the active cursor as shown, so one the app hid would
      # come back shown on `#show`; nor the window's own primitive, silent once
      # `#hide` has marked the window hidden.
      @screen.show_hardware_cursor
      alloc

      # Disabling here clears the device's `mouse_enabled` flag, so a
      # subsequent `restore_terminal` doesn't redundantly disable again.
      disable_mouse if @screen.mouse_enabled?

      # The terminal's own title back, before `rmcup`, which may pop a title
      # its `smcup` saved.
      tput.restore_title
      tput.normal_buffer
      release_cursor

      tput.flush

      # :-)
      {% if flag? :windows %}
        `cls`
      {% end %}
    end

    # Asks whether this window may be closed (Qt's `QWidget::closeEvent`):
    # emits `Event::CloseRequest` and returns whether it stayed accepted. The
    # application calls it before the default quit keys (`q`/Ctrl-Q) quit, so
    # an app with unsaved changes can refuse — and, say, ask the user instead:
    #
    # ```
    # window.on(Crysterm::Event::CloseRequest) { |e| e.ignore if document.modified? }
    # ```
    #
    # Only a question: nothing is torn down here, and `#quit`, `#close` and
    # `#destroy` never ask (the toolkit's reattach and teardown paths depend
    # on them being unconditional). With no handler the answer is `true`.
    def request_close : Bool
      e = Crysterm::Event::CloseRequest.new
      emit e
      e.accepted?
    end

    # Politely closes the window (Qt's `QWindow#close`): disconnects, emits
    # `Event::WindowClosed`, and then tears it down with `#destroy`. Returns
    # whether the window was open (`false` if already destroyed).
    #
    # The counterpart to a hard `#destroy`: handlers get the signal *first*, so
    # they can save state, reattach the surface elsewhere (`Window.open
    # into: self`), or count it out of a multi-window run. Disconnecting before
    # emitting is exactly what the terminal-emulator-close watcher does
    # (`#on_window_closed`), so both close paths look identical to a handler —
    # and a handler that reattaches survives: the `#destroy` below is skipped
    # when the handler re-established a connection.
    #
    # Re-entrancy is safe: a handler that destroys the window itself — as
    # `Application.exec_all` does — just makes the `#destroy` below a no-op, so
    # there is no double teardown.
    def close : Bool
      return false if @destroyed
      disconnect
      emit Crysterm::Event::WindowClosed, self
      destroy unless @destroyed || @connected
      true
    end

    # Closes the window if it agrees (Qt's `QWidget::close`, the user-facing
    # one): asks through `#request_close` and, when no `Event::CloseRequest`
    # handler ignored it, closes through `#close`. Returns whether it closed —
    # `false` when a handler refused (an unsaved-changes guard, which asks the
    # user and closes on their answer) or the window was already gone. What a
    # Window → Close entry calls: one window of several goes, and the
    # application runs on with the others; with the last one the loop ends
    # (`Application#quit_on_last_window_closed?`).
    def try_close : Bool
      return false if @destroyed || !request_close
      close
    end

    # Destroys self and removes it from the global list of `Screen`s. Also
    # removes all global events relevant to the object. If no screens remain,
    # the app is reset to its initial state.
    def destroy
      return if @destroyed
      @destroyed = true

      # Signal the render fiber to exit, then wake it so it notices.
      @render_stop = true
      schedule_render
      # Nothing drains the `post` queue from here on: close it, so a job
      # posted to the dead window is dropped rather than parked for good, and
      # a poster blocked on a full queue (a `#pump` reader) wakes and ends.
      @ui_queue.close

      # Same for the resize fiber: flag it, then poke the channel
      # so it wakes and exits instead of looping forever on `receive`, pinning
      # this destroyed window and possibly resizing it after teardown.
      @resize_stop = true
      schedule_resize

      # Stop the stylesheet hot-reload monitor thread, if one is running.
      unwatch_stylesheet

      # Destroy the widget tree so resource-holding widgets release cleanly (a
      # `Terminal` PTY, `Media`/animation decode fibers, a `Log` fd) instead of
      # being dropped for the GC to reclaim whenever. Done BEFORE `disconnect`, so
      # each `#destroy` still runs against a connected window.
      #
      # Iterate a SNAPSHOT: a top-level widget's `#destroy` ends in
      # `detach_from_tree`, which removes it from `@children` mid-loop — the same
      # reason `Widget#destroy` dups its own children. The teardown is
      # bottom-up: `Widget#destroy` recurses into its children first, then
      # detaches.
      #
      # A widget's teardown can itself raise — a handler on its `Destroy`, or
      # on the focus rewind its removal triggers. One raising widget must not
      # leave its siblings attached, and above all must not skip the terminal
      # restore below: the `@destroyed` latch above makes every later
      # `#destroy` (the `at_exit` net's, a signal's) a no-op, so the terminal
      # would stay raw, in the alt buffer, for good. Each child is torn down
      # on its own; the first error is re-raised once the window is fully
      # gone, so the caller (`Application#quit`, a spec's `ensure`) still
      # sees the bug. Later ones are logged.
      #
      # Focus leaves first (`#release_focus`), with a `FocusOut` and no
      # successor, so no `FocusIn` handler runs against a half-gone tree. A
      # `FocusOut` handler raising is a teardown error like any other: kept,
      # and the teardown goes on.
      error = nil
      begin
        release_focus
      rescue ex
        error = ex
      end
      @children.dup.each do |c|
        c.destroy
      rescue ex
        if error
          ::Log.error(exception: ex) { "Crysterm: another widget teardown raised during Window#destroy" }
        else
          error = ex
        end
      end

      # The `#pump` `done` callbacks posted but not run are not dropped with
      # the queue's other jobs: they release what their readers held.
      if ex = run_pump_releases
        if error
          ::Log.error(exception: ex) { "Crysterm: a Window#pump done callback raised during Window#destroy" }
        else
          error = ex
        end
      end

      # A `#prompt`/`#ask` caller still parked gets a cancellation: its
      # dialog, queued or open, is gone with the window.
      release_answer_waiters

      # Tear down the terminal connection (restores the terminal, stops the
      # input fiber, closes owned IO and any spawned window). For the
      # launching screen this is `leave` plus line-discipline restore;
      # for screens bound to spawned windows it also closes the window.
      disconnect

      # Uninstall every action shortcut installed on this window: the
      # class-level `Action` shortcut registry (`@@accelerators`) holds the
      # window and its window-level `KeyPress` subscription, so without this a
      # destroyed window with installed actions stays pinned forever.
      # Idempotent — a no-op when nothing is (or is no longer) installed.
      Action.uninstall_shortcuts self

      # Drop this surface from its `Application`'s registry so input is no
      # longer routed to it and it stops counting as an `active_window` (the
      # app emits `ScreenRemoved` if its device is now unused). The global
      # `Window.instances` teardown registry is cleared separately by `super`
      # below; see the registry note on `Application`.
      application.try &.remove self

      # XXX Blessed does this here (undoes the setup from initialize):
      #    process.removeListener('uncaughtException', Screen._exceptionHandler);
      #    process.removeListener('SIGTERM', Screen._sigtermHandler);
      #    process.removeListener('SIGINT', Screen._sigintHandler);
      #    process.removeListener('SIGQUIT', Screen._sigquitHandler);
      #    process.removeListener('exit', Screen._exitHandler);
      #  this.destroyed = true;
      #  this.emit('destroy');
      #  this._destroy();

      # `Event::Destroy` goes out last, to every handler: one that raises
      # must not keep the ones after it — the toolkit's own among them — from
      # learning that the window is gone. A raising one is a teardown error
      # like the others above.
      if Window.instances.delete self
        emit_rescued(Crysterm::Event::Destroy).try &.each do |raised|
          if error
            ::Log.error(exception: raised) { "Crysterm: a Destroy handler raised during Window#destroy" }
          else
            error = raised
          end
        end
      end
      raise error if error
    end

    # For compatibility with widgets; as a side-effect, screens can have
    # padding. A widget at position (0,0) is positioned after padding.
    # (`Padding.default` is empty; `Padding.new` would default to 1 cell.)
    getter padding = Padding.default

    # :ditto:
    def padding=(value : Padding) : Padding
      @padding = value
      update if @renders > 0
      value
    end

    # Space taken by decorations on the left, subtracted from widget total width
    def ileft
      @padding.left
    end

    # Space taken by decorations on top, subtracted from widget total height
    def itop
      @padding.top
    end

    # Space taken by decorations on the right, subtracted from widget total width
    def iright
      @padding.right
    end

    # Space taken by decorations on bottom, subtracted from widget total height
    def ibottom
      @padding.bottom
    end

    # Total horizontal inset: `ileft + iright`. **Not** a width — the content
    # width is `awidth - ihorizontal`.
    def ihorizontal : Int32
      p = @padding
      p.left + p.right
    end

    # Total vertical inset: `itop + ibottom`. **Not** a height — the content
    # height is `aheight - ivertical`.
    def ivertical : Int32
      p = @padding
      p.top + p.bottom
    end
  end
end
