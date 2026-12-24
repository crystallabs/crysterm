require "./macros"

require "./screen_attributes"
require "./screen_cursor"
require "./screen_input"
require "./screen_mouse_device"
require "./screen_osc"

module Crysterm
  # How a `Screen` built without explicit IO chooses between a real terminal and
  # a headless (in-memory) connection. See `Crysterm.headless?`.
  enum Headless
    Auto   # Decide automatically: headless iff the app is non-interactive (output is not a TTY)
    Always # Always headless, even on a real terminal
    Never  # Always use the real terminal, even when non-interactive
  end

  # Explicit output color-depth override, independent of what the terminal
  # advertises. Drives color reduction at output time.
  enum ColorDepth
    Auto      # Terminal detection (+ the NO_COLOR / FORCE_COLOR / CLICOLOR env vars)
    None      # Monochrome: no color; a cell's polarity goes through reverse video (`SGR.monochrome`), styles like bold still apply
    Basic     # 8 ANSI colors
    Ansi      # 16 ANSI colors (8 normal + 8 bright)
    Xterm256  # 256-color palette
    TrueColor # 24-bit RGB

    # The terminal color-count this depth maps to in `Screen#color_count` terms.
    # `Auto` has no fixed count and returns `nil`.
    def to_count : Int32?
      case self
      in Auto      then nil
      in None      then 1
      in Basic     then 8
      in Ansi      then 16
      in Xterm256  then 256
      in TrueColor then 0x1000000
      end
    end
  end

  # The physical terminal/device — the `QScreen` analogue of the Qt object
  # model. Owns everything binding Crysterm to a concrete tty: the IO fds, the
  # `Tput` control-sequence generator, the statically-derived `DrawCaps`, the
  # device cell size (`width`/`height`), the output color depth and SGR
  # encoding, and the terminal's pixel cell geometry.
  #
  # A `Window` (the surface) *has-a* `Screen` and delegates to it. Splitting the
  # device out lets one app drive multiple ttys, and powers detach/reattach: a
  # `Window` survives while its `Screen` is rebuilt.
  class Screen
    include Mixin::Name

    # Input IO.
    #
    # NOTE: never `STDIN.dup` — the `initialize(@input = @input)` default is
    # evaluated on *every* `Screen.new`, and a dup'd IO aliases the same fd with
    # `close_on_finalize=true`, so a discarded alias closes the shared STDIN fd
    # on GC. Use the std stream directly.
    property input : IO = Screen.default_input

    # Output IO. See the note on `input` re: not using `STDOUT.dup`.
    property output : IO = Screen.default_output

    # Error IO (could redirect error output to a particular widget). See the
    # note on `input` re: not using `STDERR.dup`.
    property error : IO = Screen.default_error

    # Default input/output/error IO for a `Screen` (or `Direct`) built without
    # explicit streams: the real std stream when interactive, else a fresh
    # per-call `IO::Memory` so a headless connection has its own buffer and
    # headless input reads never consume rendered output.
    #
    # Input has one more case: an interactive app whose `STDIN` is not a
    # terminal because the *document* arrived on it (`cmd | app`, `app <
    # file`), while the output is a terminal the user is typing at. Keys then
    # come from the `#controlling_terminal`; `STDIN` stays the default only
    # when no terminal can be opened.
    def self.default_input : IO
      return IO::Memory.new if Crysterm.headless?
      return STDIN if STDIN.tty?
      controlling_terminal || STDIN
    end

    # The process's controlling terminal opened read/write for keyboard input,
    # or `nil` when there is none. Opened once and shared: the input default
    # is evaluated on every `Screen.new`, and a descriptor per call would be
    # one to leak, or (with `close_on_finalize`) to close under a sibling on
    # GC — the same reason the default never `STDIN.dup`s.
    #
    # The device is reached by name through the first standard stream that is
    # a terminal (see `.terminal_path`), falling back to the `/dev/tty` alias,
    # which macOS's kqueue refuses (`kevent: Invalid argument`) and so is not
    # tried first. Opened the way the standard library opens a terminal
    # stdin: its own descriptor, unbuffered.
    def self.controlling_terminal : IO::FileDescriptor?
      @@controlling_terminal ||= open_controlling_terminal
    end

    @@controlling_terminal : IO::FileDescriptor?

    private def self.open_controlling_terminal : IO::FileDescriptor?
      path = terminal_path(STDOUT) || terminal_path(STDERR) || "/dev/tty"
      fd = LibC.open(path, LibC::O_RDWR | LibC::O_CLOEXEC)
      return if fd == -1
      io = IO::FileDescriptor.new(fd)
      io.sync = true
      io
    end

    # The device path of the terminal behind *io* (`/dev/ttys003`,
    # `/dev/pts/0`), or `nil` when *io* is not a terminal.
    def self.terminal_path(io : IO) : String?
      return unless io.is_a?(IO::FileDescriptor) && io.tty?
      buffer = uninitialized UInt8[256]
      return unless LibC.ttyname_r(io.fd, buffer, buffer.size) == 0
      String.new(buffer.to_unsafe)
    end

    # :ditto:
    def self.default_output : IO
      Crysterm.headless? ? IO::Memory.new : STDOUT
    end

    # :ditto:
    def self.default_error : IO
      Crysterm.headless? ? IO::Memory.new : STDERR
    end

    # Force Unicode (UTF-8) even if terminfo auto-detection did not find support for it?
    property? force_unicode : Bool = Config.screen_force_unicode

    # Whether the terminal advances two columns for a VS16 emoji-presentation
    # cluster (`❤️`, `🖼️`), as the width tables count it: the device's
    # emulator identity decides (`Tput::Emulator#vs16_widens?` — every
    # terminal measured does, Apple Terminal does not), with no identity
    # (headless, unknown) assumed to widen. On a terminal that does not, the
    # drawer pads such a cluster with a space to keep the cursor in step.
    # Settable, for an app or a spec that knows better than the identity.
    property vs16_widens : Bool? = nil

    # :ditto: — resolved.
    def vs16_widens? : Bool
      if (v = @vs16_widens).nil?
        @tput.emulator?.try(&.vs16_widens?) != false
      else
        v
      end
    end

    # Which set of chrome glyphs widgets pick from the `Glyphs` registry
    # (`ascii` / `unicode` / `extended`). A proactive *choice* of characters —
    # the reactive draw-time ACS/`ascii_fallback` reduction still applies on
    # terminals that can't render the chosen set. Left at its `screen.glyphs`
    # default, a device on a real tty auto-upgrades to `extended` on a
    # modern-font terminal; an explicit config value or `#glyph_tier=` pins the
    # tier and disables auto-detection.
    getter glyph_tier : Glyphs::Tier = Config.screen_glyphs

    # Whether the tier was chosen explicitly — from env/file/CLI/runtime rather
    # than the registered default. Pins `glyph_tier` against `#auto_glyph_tier`.
    getter? glyph_tier_explicit : Bool = !Config["screen.glyphs"].source.default?

    # Explicitly chooses the glyph tier, pinning it against auto-detection.
    def glyph_tier=(value : Glyphs::Tier)
      @glyph_tier_explicit = true
      @glyph_tier = value
    end

    # Whether block-border/thin-shadow corners may use the Unicode 16 octant
    # glyphs (U+1CD00… — quarter-height corner arms, pixel-exact where the
    # sextant pieces approximate). Left at its `screen.glyphs_octants` default
    # (false), a device on a real tty auto-enables it when the terminal is
    # identified as rendering the range (`Tput::Emulator#legacy_computing_octant?`
    # — e.g. kitty ≥ 0.40); an explicit config value or `#glyph_octants=` pins
    # the choice and disables detection. Kept separate from `#glyph_tier`:
    # octants are years newer than the rest of the `extended` repertoire, so
    # Extended-tier terminals don't uniformly have them.
    getter? glyph_octants : Bool = Config.screen_glyphs_octants

    # Whether octant use was chosen explicitly — from env/file/CLI/runtime
    # rather than the registered default. Pins against `#auto_glyph_tier`.
    getter? glyph_octants_explicit : Bool = !Config["screen.glyphs_octants"].source.default?

    # Explicitly enables/disables octant corners, pinning against detection.
    def glyph_octants=(value : Bool)
      @glyph_octants_explicit = true
      @glyph_octants = value
    end

    # User option: enable grapheme/full-Unicode-aware rendering — text is
    # measured and laid out by terminal **column width** (`Crysterm::Unicode`)
    # rather than one column per codepoint, grapheme clusters stay intact, and
    # wide characters occupy two cells.
    @full_unicode : Bool = Config.screen_full_unicode

    # :ditto:
    def full_unicode=(@full_unicode : Bool)
    end

    # The `full_unicode` *option* as set, before the terminal-capability gate
    # (`#full_unicode_effective?`) applies. Symmetric with `#full_unicode=`, and
    # what to copy when cloning options to a new device.
    def full_unicode? : Bool
      @full_unicode
    end

    # Whether grapheme/column-width-aware rendering is *in effect*: the
    # `full_unicode` option is on AND the terminal can render Unicode. The
    # single gate consulted by the content engine, renderer, and drawer.
    def full_unicode_effective? : Bool
      @full_unicode && tput.features.unicode?
    end

    # Device width, in cells.
    getter width = 1

    # Device height, in cells.
    getter height = 1

    # Explicitly sets the device width, **pinning** the axis exactly like
    # passing `width:` to the constructor does (`explicit_width?`): a pinned
    # axis is no longer overwritten by the size probed/reported from the
    # terminal (`#adopt_terminal_size`, `#resize`). Internal terminal-tracking
    # updates write `@width` directly instead, so they honor the pin.
    def width=(value : Int32)
      @explicit_width = true
      @width = value
    end

    # :ditto:
    def height=(value : Int32)
      @explicit_height = true
      @height = value
    end

    # The device's size in cells ↔ `QScreen::size`. The `Size` value-object
    # view of `#width`/`#height`.
    def size : Size
      Size.new width, height
    end

    # The device's rectangle in cells, origin `(0, 0)` ↔ `QScreen::geometry`.
    # A physical terminal has no position within a larger desktop, so the
    # origin is always the top-left cell.
    def geometry : Rectangle
      Rectangle.of_edges 0, 0, width, height
    end

    # A short, human-readable identification: class, `#name` when set, and the
    # device size — e.g. `Screen "tty1" 80x24`.
    def to_s(io : IO) : Nil
      io << "Screen"
      (n = name) && !n.empty? && (io << ' ' << n.inspect)
      io << ' ' << width << 'x' << height
    end

    # :ditto:
    def inspect(io : IO) : Nil
      io << "#<"
      to_s io
      io << '>'
    end

    # Whether `width` / `height` were each given explicitly to the constructor.
    # A pinned axis must not be overwritten by the size probed from the terminal.
    # Kept per-axis so an **inline** window can pin its `height` (its reserved
    # region size) while its `width` still tracks the terminal.
    getter? explicit_width = false

    # :ditto:
    getter? explicit_height = false

    # Releases the pin that `#width=` (or a constructor `width:`) placed on the
    # axis: the device resumes tracking the terminal size from the next
    # probe/resize report on. The way back that the pinning setter previously
    # lacked.
    def unpin_width : Nil
      @explicit_width = false
    end

    # :ditto:
    def unpin_height : Nil
      @explicit_height = false
    end

    # Whether either axis is pinned (device size doesn't fully follow the
    # terminal).
    def explicit_size? : Bool
      @explicit_width || @explicit_height
    end

    # Terminal cell size in pixels, detected once at startup (`0` = terminal
    # reported none). Set by `#detect_cell_geometry`; drives the CSS cell
    # aspect ratio and is a source for pixel-addressed graphics.
    property cell_pixel_width = 0
    property cell_pixel_height = 0

    # Instance of `Tput`, used for generating term control sequences.
    getter tput : ::Tput

    # Per-terminal draw capabilities, derived once per `@tput` via
    # `#compute_draw_caps` rather than re-queried every frame. Includes the
    # static, parameter-free sequence bytes (`smacs`/`rmacs`/`el`) the drawer
    # writes straight into the frame buffer.
    # :nodoc:
    record DrawCaps,
      has_bce : Bool,
      parm_right_cursor : Bool,
      alt_charset : Bool,
      broken_acs : Bool,
      term_unicode : Bool,
      u8 : Int32?,
      ncolors : Int32,
      acscr : Hash(Char, Char),
      smacs : Bytes,
      rmacs : Bytes,
      el : Bytes,
      # Cursor-bracket sequences (`sc`/`rc`/`civis`/`cnorm`, with
      # DECSC/DECRC/DECTCEM ANSI fallbacks) used to wrap each painted frame in
      # save+hide … restore+show, so the hardware cursor doesn't streak across
      # the multi-write redraw. Captured once: going through `tput.save_cursor`/…
      # per frame re-`dup`s the capability and costs ~48-80 B of garbage a frame.
      save_cursor : Bytes,
      restore_cursor : Bytes,
      hide_cursor : Bytes,
      show_cursor : Bytes,
      # Whether tput verified the terminal's `cup`/`cuf`/… are byte-for-byte
      # standard ANSI. When true, hot-path cursor moves are emitted as direct
      # inline ANSI; when false they route through tput for a non-conforming
      # terminal.
      ansi_cursor : Bool

    # The per-terminal draw capabilities. Must be recomputed wherever `@tput` is
    # created or re-probed, so it is never derived per frame.
    getter draw_caps : DrawCaps

    # The `Application` this device is registered with — the dispatcher the
    # input read fiber routes parsed events to. The fiber falls back to
    # `Application.global` while nil.
    #
    # The setter is `protected`: the back-link must stay in step with
    # `Application#windows`, so it is written only by `Application#add`.
    getter application : Application? = nil
    protected setter application

    def initialize(
      @input = @input,
      @output = @output,
      @error = @error,
      @force_unicode = @force_unicode,
      @full_unicode = @full_unicode,
      width : Int32? = nil,
      height : Int32? = nil,
      terminfo : Bool | Unibilium = true,
    )
      terminfo = case terminfo
                 in true
                   begin
                     Unibilium.from_env
                   rescue Unibilium::Error
                     # No usable terminfo for $TERM (e.g. unset, as on CI
                     # runners); fall back so a Screen is still constructible.
                     Unibilium.from_terminal Config.terminal_fallback_term
                   end
                 in false, nil
                   nil
                 in Unibilium
                   terminfo.as Unibilium
                 end

      # Control sequences must reach the terminal promptly. A caller-supplied
      # output (e.g. a second terminal via `File.open`) is fully buffered by
      # default, leaving the screen blank; force sync however it was obtained.
      # Standard error is about to become this screen: see `Crysterm.install_log_file`.
      Crysterm.install_log_file if @output.tty?
      if (output = @output).responds_to?(:sync=)
        output.sync = true
      end

      # `probe: false`: the live round-trip puts the tty into raw mode while it
      # waits, so it is deferred to `#probe!` (after registration) where an
      # interrupt gets cleaned up. `compute_draw_caps` reads only
      # terminfo-static capabilities, so deferring is safe.
      @tput = ::Tput.new(
        terminfo: terminfo,
        input: @input,
        output: @output,
        force_unicode: @force_unicode,
        use_buffer: false,
        probe: false,
      )
      @draw_caps = compute_draw_caps

      # Resolve the automatic glyph tier from the env-detected identity;
      # re-resolved once XTVERSION hardens it. No-op when a tier was pinned.
      auto_glyph_tier
      # Same cadence for the identity-derived capability flags (DEC 2026
      # synchronized output, OSC 8 hyperlinks, OSC 22 pointer shapes).
      Terminal::Capabilities.apply @tput

      width.try { |w| @explicit_width = true; @width = w }
      height.try { |h| @explicit_height = true; @height = h }
    end

    # Whether `#probe` has completed on this device. Constructing a sibling
    # `Window` on an already-probed shared device (`Window.new(screen: dev)`)
    # checks this to skip the redundant re-probe: the probe's synchronous
    # reply reads would race the device's live input fiber for the same bytes
    # — replies stolen by the parked reader arrive as garbage key events while
    # the probe times out into degraded capabilities.
    getter? probed = false

    # Runs the deferred live terminal probe that the constructor skipped. No-op
    # on a non-tty.
    #
    # The probe can upgrade capabilities the constructor could only guess at
    # from env/terminfo — most notably confirming 24-bit truecolor via a DECRQSS
    # SGR readback. `@draw_caps` snapshots the color depth, so it MUST be
    # recomputed afterward or rendering keeps downsampling to the stale
    # pre-probe depth.
    # Repeats the probe's VS16 width measurement (`Tput#probe_vs16_width!`)
    # — a window calls it from `#enter`, once it is in the buffer it draws
    # in (the alternate screen, or the normal buffer for an inline window),
    # since the answer can differ between the two (iTerm2 widens on the
    # normal buffer only). Only after a probe ran on this device, and the
    # caller guarantees no input reader is live.
    def measure_vs16_width : Nil
      return unless ::Superconf.tput_probe && @probed
      @tput.probe_vs16_width!
    end

    def probe : Nil
      return unless ::Superconf.tput_probe
      @tput.probe!
      # The live negotiation for this device has run (a no-op on a non-tty,
      # but re-running it would learn nothing more). A sibling `Window`
      # constructed on this device later must not repeat it.
      @probed = true
      @draw_caps = compute_draw_caps
      # The probe's XTVERSION reply refines the emulator identity — confirming
      # or revoking an env-detected modern-font terminal — so re-resolve the
      # glyph tier in both directions.
      auto_glyph_tier
      # And re-derive the identity-based capability flags from the hardened
      # identity (recomputed from scratch, so a revoked identity revokes them).
      Terminal::Capabilities.apply @tput
    end

    # Applies `Glyphs.detected_tier` (upgrade to `extended` on a
    # Unicode-capable kitty/WezTerm/Ghostty/iTerm2/Apple Terminal, else the `unicode` default)
    # while no tier was pinned explicitly. Only on a real tty: a
    # headless/redirected device isn't rendered by the emulator the environment
    # describes, and its output must not depend on where the process was
    # launched from.
    private def auto_glyph_tier : Nil
      return if !@output.tty?
      @glyph_tier = Glyphs.detected_tier(@tput) unless @glyph_tier_explicit
      # Octants ride the same detection cadence but their own, stricter gate:
      # the emulator must be identified as rendering the Unicode 16 range
      # (version-aware — see `Tput::Emulator::OCTANT_SUPPORT`).
      @glyph_octants = Glyphs.detected_octants(@tput) unless @glyph_octants_explicit
    end

    # Reads the terminal size into `width`/`height` from this device's own `tput`
    # (which sized itself from its own output fd). Skipped when the size was
    # pinned explicitly at construction (headless / fixed-size).
    def adopt_terminal_size : Nil
      @width = tput.screen.width unless @explicit_width
      @height = tput.screen.height unless @explicit_height
    end

    # Applies a new size from a resize event, honoring the explicit-size pin.
    def resize(width : Int32, height : Int32) : Nil
      @width = width unless @explicit_width
      @height = height unless @explicit_height
    end

    # Builds and returns a **fresh** device for a new connection (a new IO
    # pair). Reuses this device's read-only terminfo and carries its options
    # across, so only the tty changes; the new device sizes itself from the new
    # terminal.
    #
    # Returns a *new* `Screen` rather than mutating this one: the previous
    # connection's input fiber stays bound to the **old** device (its now-closed
    # fd), so it can never steal input on the new tty or restore cooked mode on
    # it. Once the window swaps to the returned device, the old one is discarded.
    def reconnected(input : IO, output : IO) : Screen
      s = Screen.new(
        input: input,
        output: output,
        error: @error,
        force_unicode: @force_unicode,
        full_unicode: @full_unicode,
        # Carry the explicit-size pins across: a pinned axis (an inline window's
        # reserved `height`, a test's fixed size) must keep its value on the new
        # device. An unpinned axis passes `nil` and is sized from the new
        # terminal below.
        width: (@explicit_width ? @width : nil),
        height: (@explicit_height ? @height : nil),
        # Reuse the existing read-only terminfo; `false` on the rare chance
        # this device was built without one.
        terminfo: tput.terminfo || false,
      )
      # Take the size straight from the new terminal. `reset_screen_size`
      # ioctls the fd, which raises on a non-tty (pipe/file/memory) — tolerate
      # that for headless/redirected use.
      begin
        s.tput.reset_screen_size
      rescue
      end
      # Adopt honoring the pins carried above (a direct `s.width = ...`
      # assignment is wrong here: the setter *pins* the axis, so the new device
      # would stop tracking its terminal).
      s.adopt_terminal_size
      # Carry a runtime `glyph_tier=` pin across too: the new device derives
      # `@glyph_tier_explicit` from config alone, so without this a runtime pin
      # is lost and the reattach's `probe!` re-runs auto-detection over it.
      s.glyph_tier = @glyph_tier if glyph_tier_explicit?
      s.glyph_octants = @glyph_octants if glyph_octants_explicit?
      # The pointer-shape policy is the application's choice, not a property
      # of the terminal left behind.
      s.mouse_cursor_shaping = @mouse_cursor_shaping
      # So is its request for pixel coordinates.
      s._mouse_pixels_wanted = @_mouse_pixels_wanted
      s
    end

    # Derives the draw capabilities from the current terminal. The shim is
    # always present (terminfo always resolves, with a fallback term), so
    # `not_nil!` cannot fail.
    private def compute_draw_caps : DrawCaps
      s = tput.shim.not_nil! # ameba:disable Lint/NotNil
      DrawCaps.new(
        has_bce: !!(tput.has? &.back_color_erase?),
        parm_right_cursor: !s.parm_right_cursor?.nil?,
        alt_charset: !s.enter_alt_charset_mode?.nil?,
        broken_acs: tput.features.broken_acs?,
        term_unicode: tput.features.unicode?,
        u8: tput.terminfo.try(&.extensions.get_num?("U8")),
        ncolors: color_count,
        acscr: tput.features.acscr,
        smacs: (s.smacs? || Bytes.empty).dup,
        rmacs: (s.rmacs? || Bytes.empty).dup,
        el: (s.el? || Bytes.empty).dup,
        # The ANSI fallbacks are exactly what tput's own `save_cursor`/… emit
        # when a terminal lacks the capability, so the bytes match either way.
        save_cursor: (s.sc? || "\e7".to_slice).dup,
        restore_cursor: (s.rc? || "\e8".to_slice).dup,
        hide_cursor: (s.civis? || "\e[?25l".to_slice).dup,
        show_cursor: (s.cnorm? || "\e[?25h".to_slice).dup,
        ansi_cursor: tput.features.ansi_cursor?,
      )
    end

    # Best-effort budget for each terminal cell-size query. A responsive
    # terminal answers in well under a millisecond; this only bounds the wait
    # when it stays silent, kept small to never stall startup. Tunable via
    # `screen.cell_query_timeout` (`CRYSTERM_SCREEN_CELL_QUERY_TIMEOUT`).
    def self.cell_query_timeout : Time::Span
      Config.screen_cell_query_timeout
    end

    # Detects the terminal's cell size in pixels at startup and feeds the
    # derived aspect ratio to the CSS layer. Prefers the `TIOCGWINSZ` ioctl (no
    # round-trip); falls back to querying via XTWINOPS when the kernel carries
    # no pixel size (common under tmux/screen/ssh). MUST run before the input
    # listen loop spawns — the fallback is a synchronous read that would race it.
    # Leaves the CSS default untouched when the terminal reports nothing.
    def detect_cell_geometry : Nil
      cp = terminal_cell_pixels || query_cell_pixels
      apply_cell_pixels(cp[0], cp[1]) if cp
    end

    # Re-probes the device and re-detects cell geometry, in that order, for the
    # device-swap sites (`Window#screen=`, `Window#switch_terminal`) that adopt
    # a fresh/replacement terminal. This ordered pair MUST NOT run while the
    # input fiber reads the fd (both the probe and `detect_cell_geometry`'s
    # fallback are synchronous reads that would race it), so a listening device
    # is serialized here: stop old input → probe → detect_cell_geometry →
    # start_input. `stop_input` ends the old fiber's read, so the probe has the
    # input to itself.
    # The constructor deliberately does NOT use this helper — it
    # splits the same two calls around theme/stylesheet setup (unit'd styles
    # derive from probe results), so they can't run adjacently.
    protected def reprobe_and_detect_geometry : Nil
      was_listening = listening?
      stop_input if was_listening
      probe
      detect_cell_geometry
      start_input if was_listening
    end

    # Re-reads the terminal's cell pixel size on resize, catching font/zoom
    # changes arriving as `SIGWINCH`. Uses the `TIOCGWINSZ` ioctl *only*: the
    # input listen loop is active by now, so the escape-sequence fallback would
    # race it and must never run here.
    def refresh_cell_geometry : Nil
      if cp = terminal_cell_pixels
        apply_cell_pixels(cp[0], cp[1])
      end
    end

    # Stores a cell pixel size and feeds the derived aspect ratio (height ÷
    # width, clamped to a sane band so a bogus report can't wreck layout) to
    # the CSS layer — unless `css.cell_aspect_ratio` pins it. No-op for a
    # non-positive size.
    #
    # The CSS anchors are process-global while cell geometry is per-device, so
    # they follow a first-device-anchors policy: the first screen to report
    # claims them (`CSS::Length.measured_source`) and keeps refreshing them on
    # its own font/zoom changes, while a *different* device's report updates
    # only this screen's own state — otherwise on a multi-device app (e.g.
    # `Window.open`) whichever terminal reported last would silently
    # re-anchor every other window's `px` lengths and aspect ratio. The claim
    # is released on the anchoring device's teardown
    # (`#release_cell_geometry_anchor`) so a surviving device can take over.
    protected def apply_cell_pixels(width : Int32, height : Int32) : Nil
      return unless width > 0 && height > 0
      @cell_pixel_width = width
      @cell_pixel_height = height
      # Keep SGR-Pixels (DEC 1016) mouse decoding in step with a font/zoom
      # change: the parser divides pixel reports by this cached cell size, so a
      # stale value mis-maps every pixel event to the wrong cell.
      if tput.mouse_cell_pixels
        tput.mouse_cell_pixels = {width, height}
      elsif @mouse_enabled && mouse_pixels_wanted?
        # A pixel request made while the cell size was unknown takes effect now.
        enable_mouse
      end
      # First-device-anchors (see above): only the claiming device — or the
      # first to report — may write the process-global CSS anchors below.
      src = CSS::Length.measured_source
      return unless src.nil? || src == object_id
      CSS::Length.measured_source = object_id
      # Feed the measured cell *width* into the CSS `px` anchor so an absolute
      # `px` length maps through the terminal's real geometry rather than the
      # hardcoded `1 cell ≈ 10px` default — unless `css.px_per_cell` pins it.
      # The sibling absolute units (`pt`/`pc`) follow the new anchor through
      # their fixed CSS ratios, so `72pt` and `96px` keep agreeing.
      unless CSS::Length.px_per_cell_configured?
        CSS::Length.divisors["px"] = width.to_f
        CSS::Length.rederive_physical_from_px
      end
      return if CSS::Length.cell_aspect_ratio_configured?
      CSS::Length.cell_aspect_ratio = (height.to_f / width.to_f).clamp(1.0, 4.0)
    end

    # Releases this device's claim as the process-global CSS geometry anchor
    # (see `#apply_cell_pixels`' first-device-anchors policy) so a surviving
    # device's next report can take over. No-op when another (or no) device
    # holds the claim. Called by the window teardown paths that retire the
    # device.
    def release_cell_geometry_anchor : Nil
      CSS::Length.measured_source = nil if CSS::Length.measured_source == object_id
    end

    # The terminal's real cell size in pixels, read from `TIOCGWINSZ`
    # (`ws_xpixel`/`ws_ypixel` ÷ columns/rows), or `nil` when the terminal
    # doesn't report pixel dimensions or the output isn't a tty. `struct
    # winsize`, `ioctl` and `TIOCGWINSZ` are already bound on `LibC` by the
    # term-window shard — reused here as `LibC::Winsize`.
    private def terminal_cell_pixels : Tuple(Int32, Int32)?
      tty = output
      return unless tty.is_a?(IO::FileDescriptor)
      ws = LibC::Winsize.new
      return unless LibC.ioctl(tty.fd, LibC::TIOCGWINSZ, pointerof(ws)) == 0
      xp = ws.ws_xpixel.to_i
      yp = ws.ws_ypixel.to_i
      c = ws.ws_col.to_i
      r = ws.ws_row.to_i
      return unless xp > 0 && yp > 0 && c > 0 && r > 0
      {xp // c, yp // r}
    rescue
      nil
    end

    # Cell pixel size `{width, height}` queried from the terminal itself, for
    # when the ioctl reported nothing. Asks via XTWINOPS 16 (cell size in
    # pixels); if unanswered, derives it from text-area size in pixels (op 14)
    # divided by the device's known size in cells. `nil` if neither answers (or
    # on a non-tty — the query no-ops instantly, so tests/pipes don't block).
    private def query_cell_pixels : {Int32, Int32}?
      if cp = tput.get_cell_size_pixels(Screen.cell_query_timeout)
        return {cp[1], cp[0]} # XTWINOPS reports {height, width}; return {width, height}
      end
      if @width > 0 && @height > 0 && (px = tput.get_text_area_size_pixels(Screen.cell_query_timeout))
        return {px[1] // @width, px[0] // @height} # {width_px ÷ cols, height_px ÷ rows}
      end
      nil
    end
  end
end
