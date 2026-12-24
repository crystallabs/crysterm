module Crysterm
  # A widget's drop shadow.
  class Shadow
    include SidedGeometry

    # A fresh zero shadow ("no shadow": all sides 0). Must never be a shared
    # singleton: `Shadow` is mutable and every `Style` gets one, so a shared
    # instance would let one style's edit leak into all others.
    def self.default : Shadow
      new 0, 0, 0, 0
    end

    # The shared frozen zero shadow `Style#shadow_view` returns for a style
    # with no shadow of its own.
    ZERO = default.freeze!

    # Per-side extents: `left`/`right` are widths, `top`/`bottom` heights. The
    # resting defaults are asymmetric — a classic right/bottom drop shadow
    # (`right: 2, bottom: 1`, none on the left/top).
    SidedGeometry.sided_int_properties right: 2, bottom: 1

    # Shadow opacity value (0 == full transparency, 1 == full opacity)
    property opacity : Float64 = 0.5

    # Thickness of a *thin* shadow, as a fraction of the cell width — the same
    # unit and aspect compensation as `Border#ratio`, resolved through the
    # shared block-ink tables (`Glyphs::SeqRole::BorderRamp*`). Set, each band
    # derives its half-block glyph automatically: the shadow tone hugs the
    # widget edge at this thickness and the glyph paints the untouched
    # backdrop over the cell remainder (see `#glyph_octet` and
    # `Window#blend_region`), so `Shadow.new(right: 1, bottom: 1, ratio: :half)`
    # replaces hand-picking `▄`/`▐` per side. A band whose ink consumes its
    # whole cell derives no glyph and degrades to the classic full-cell blend
    # — at `1.0` (a full column) that's the left/right bands, while top/bottom
    # ink the on-screen equivalent, half a cell. `nil` (the default) leaves
    # only explicitly set chars in effect.
    property ratio : Float64? = nil

    # Sets `#ratio` by named preset: `:thin` (an eighth), `:quarter`, `:half`,
    # `:full` (see `Glyphs::BLOCK_RATIOS`).
    def ratio=(name : Symbol)
      @ratio = Glyphs::BLOCK_RATIOS[name.to_s]? ||
               raise ArgumentError.new "Unknown shadow ratio #{name.inspect} (known: #{Glyphs::BLOCK_RATIOS.keys.join(", ")})"
    end

    # Optional glyphs used to paint a *thin* shadow: a band with a glyph set is
    # drawn with that half-block character rather than by darkening the whole
    # cell, so the shadow occupies only part of a cell. `nil` (the default) keeps
    # the classic full-cell alpha-blended shadow.
    #
    # The shadow tone is the cell *background* and the glyph's foreground carries
    # the untouched backdrop over the other half, so pick the glyph whose *solid*
    # half faces away from the widget: `▄` shadows the top half (a bottom-edge
    # shadow), `▀` the bottom, `▐` the left half (a right-edge shadow), `▌` the
    # right. Eight glyphs are selectable — four sides, four corners — since a
    # cell's height and width differ; each resolves through the group fallbacks
    # below, so you set only what differs.
    property horizontal_char : Char? = nil
    property vertical_char : Char? = nil
    property diagonal_char : Char? = nil

    @top_char : Char? = nil
    @bottom_char : Char? = nil
    @left_char : Char? = nil
    @right_char : Char? = nil
    @top_left_char : Char? = nil
    @top_right_char : Char? = nil
    @bottom_left_char : Char? = nil
    @bottom_right_char : Char? = nil

    # Per-side/per-corner overrides; each falls back to its group default above.
    setter top_char, bottom_char, left_char, right_char
    setter top_left_char, top_right_char, bottom_left_char, bottom_right_char

    # The top/bottom run glyphs (override or the `horizontal_char` axis default).
    def top_char : Char?
      @top_char || @horizontal_char
    end

    # :ditto:
    def bottom_char : Char?
      @bottom_char || @horizontal_char
    end

    # The left/right run glyphs (override or the `vertical_char` axis default).
    def left_char : Char?
      @left_char || @vertical_char
    end

    # :ditto:
    def right_char : Char?
      @right_char || @vertical_char
    end

    # The corner (diagonal) glyphs, each falling back to `diagonal_char` and then
    # to `horizontal_char` — the run along the merge line between the two bands.
    def top_left_char : Char?
      @top_left_char || @diagonal_char || @horizontal_char
    end

    # :ditto:
    def top_right_char : Char?
      @top_right_char || @diagonal_char || @horizontal_char
    end

    # :ditto:
    def bottom_left_char : Char?
      @bottom_left_char || @diagonal_char || @horizontal_char
    end

    # :ditto:
    def bottom_right_char : Char?
      @bottom_right_char || @diagonal_char || @horizontal_char
    end

    # Whether any half-block glyph is configured (any group, side or corner)
    # or a `ratio` derives them. When false the shadow is a plain full-cell
    # alpha blend, which the renderer paints on a faster, undivided path.
    def glyphs? : Bool
      return true if @ratio
      !SidedGeometry.all_nil?(horizontal_char, vertical_char, diagonal_char,
        top_char, bottom_char, left_char, right_char,
        top_left_char, top_right_char, bottom_left_char, bottom_right_char)
    end

    # The eight glyphs of a thin shadow at *tier* — one per band run and
    # corner, `nil` where that band alpha-blends its full cells. Explicit char
    # overrides win; the rest derive from `#ratio` (when set) out of the
    # shared block-ink tables, in the *complement* encoding `Window#blend_region`
    # paints: the cell background carries the shadow tone (a bg fill always
    # reaches the cell edges, so the band hugs the widget with no hairline
    # gap), while the glyph — anchored *away* from the widget — restores the
    # untouched backdrop over the remainder. So a band `n/8` thick draws the
    # `(8-n)/8` ground glyph of the opposite anchor, and a corner continues
    # its horizontal band's strip — the shifted-silhouette shape.
    def glyph_octet(tier : Glyphs::Tier, octants : Bool = false)
      dt = db = dl = dr = dtl = dtr = dbl = dbr = nil.as(Char?)
      if r = @ratio
        w8, v8 = Glyphs.block_eighths(r)
        # Ground steps (the glyph's share of the cell). 0 = no glyph left:
        # the band degrades to the classic full-cell blend.
        gv, gw = 8 - v8, 8 - w8
        # Vertical bands hug the widget's top/bottom edge, so their ground
        # anchors at the cell edge away from it — a bottom band's ground is
        # the *lower*-anchored ramp, etc. The upper/right ramps only offer
        # 1/8, 4/8 and 8/8 at the non-`extended` tiers, and the 8/8 full
        # block would erase the band entirely — cap those two at the 4/8 step
        # (nearest visible) instead.
        cap = tier.extended? ? 8 : 5
        db = gv.zero? ? nil : Glyphs.chars(Glyphs::SeqRole::BorderRampLower, tier)[gv - 1]
        dt = gv.zero? ? nil : Glyphs.chars(Glyphs::SeqRole::BorderRampUpper, tier)[Math.min(gv, cap) - 1]
        dr = gw.zero? ? nil : Glyphs.chars(Glyphs::SeqRole::BorderRampRight, tier)[Math.min(gw, cap) - 1]
        dl = gw.zero? ? nil : Glyphs.chars(Glyphs::SeqRole::BorderRampLeft, tier)[gw - 1]
        # Corner cells: the shadow is the box's silhouette shifted by the
        # offset, so each corner's ideal tone is the small `w8 × v8`
        # rectangle hugging the widget corner. `Glyphs.corner_fit` picks the
        # least-spill cover — the sextant-complement grounds, the quadrant
        # elbows, the horizontal band's strip run straight through — or, for
        # hairline shadows, no paint at all (`Glyphs::NONE`, skipped by the
        # band painter: the backdrop cell stays untouched).
        fit = Glyphs.corner_fit(w8, v8, tier, octants)
        # With sextant corners in play (third-tall notches), a 2/8 or 3/8
        # strip would leave a step where band meets corner — re-quantize the
        # strips to the matching third grounds (same trade as the border
        # runs: flush joints over nominal eighth exactness). The octant
        # corners' notches are quarter-tall, matching the honest eighth
        # strips as-is.
        if fit == :sextant && v8 >= 2
          db = Glyphs[Glyphs::Role::ShadowThirdBottom, tier]
          dt = Glyphs[Glyphs::Role::ShadowThirdTop, tier]
        end
        case fit
        when :strip
          dtl = dtr = dt
          dbl = dbr = db
        when :gap
          dtl = dtr = dbl = dbr = Glyphs::NONE
        when :octant
          dtl = Glyphs[Glyphs::Role::ShadowOctantCornerTL, tier]
          dtr = Glyphs[Glyphs::Role::ShadowOctantCornerTR, tier]
          dbl = Glyphs[Glyphs::Role::ShadowOctantCornerBL, tier]
          dbr = Glyphs[Glyphs::Role::ShadowOctantCornerBR, tier]
        when :sextant
          dtl = Glyphs[Glyphs::Role::ShadowCornerTL, tier]
          dtr = Glyphs[Glyphs::Role::ShadowCornerTR, tier]
          dbl = Glyphs[Glyphs::Role::ShadowCornerBL, tier]
          dbr = Glyphs[Glyphs::Role::ShadowCornerBR, tier]
        else # :quadrant — the elbow ground anchored at the corner's own (away) cell corner
          dtl = Glyphs.chars(Glyphs::SeqRole::BorderElbowTL, tier)[3]
          dtr = Glyphs.chars(Glyphs::SeqRole::BorderElbowTR, tier)[3]
          dbl = Glyphs.chars(Glyphs::SeqRole::BorderElbowBL, tier)[3]
          dbr = Glyphs.chars(Glyphs::SeqRole::BorderElbowBR, tier)[3]
        end
      end
      {t: top_char || dt, b: bottom_char || db,
       l: left_char || dl, r: right_char || dr,
       tl: top_left_char || dtl, tr: top_right_char || dtr,
       bl: bottom_left_char || dbl, br: bottom_right_char || dbr}
    end

    # Whether the sides were left for the light to place: a shadow
    # constructed without any explicit side (`Shadow.new`, `shadow: true`,
    # the `Floating` look) resolves them per render from the scene light via
    # `#resolved_sides` — the shadow falls on the sides facing away from the
    # light, so re-lighting the scene re-places every auto shadow. Any
    # explicit side extent pins all four.
    getter? auto_sides : Bool = false

    # The per-side extents this shadow renders with under *light*:
    # `{left, top, right, bottom}`. The stored sides when explicitly set;
    # under `#auto_sides?` the light's away-facing sides at the classic
    # extents — 2-cell left/right bands, 1-cell top/bottom (a cell is ~2x
    # taller than wide), except a thin (`#ratio`) shadow whose side bands
    # narrow to 1 cell (a 1-cell band reads about as thin as a half-cell
    # tall one). Under the default NW directional light this resolves to
    # the classic `right: 2, bottom: 1` (or `1/1` thin) exactly.
    def resolved_sides(light : Light) : {Int32, Int32, Int32, Int32}
      return {@left, @top, @right, @bottom} unless auto_sides?
      h = @ratio ? 1 : 2
      {light.shadow_side?(Side::Left) ? h : 0,
       light.shadow_side?(Side::Top) ? 1 : 0,
       light.shadow_side?(Side::Right) ? h : 0,
       light.shadow_side?(Side::Bottom) ? 1 : 0}
    end

    # How far the shadow paints past its box on each side under *light*:
    # `{left, top, right, bottom}`. `#resolved_sides`, plus the one cell each
    # band of an auto shadow spills past its free ends under a `Spot` light.
    def painted_extents(light : Light) : {Int32, Int32, Int32, Int32}
      l, t, r, b = resolved_sides light
      if auto_sides? && light.kind.spot?
        spill_v = l > 0 || r > 0 ? 1 : 0
        spill_h = t > 0 || b > 0 ? 1 : 0
        l = Math.max l, spill_h
        r = Math.max r, spill_h
        t = Math.max t, spill_v
        b = Math.max b, spill_v
      end
      {l, t, r, b}
    end

    def initialize(
      left : Int32? = nil,
      top : Int32? = nil,
      right : Int32? = nil,
      bottom : Int32? = nil,
      @opacity = @opacity,
      @horizontal_char = @horizontal_char,
      @vertical_char = @vertical_char,
      @diagonal_char = @diagonal_char,
      ratio : (Float64 | Symbol)? = nil,
    )
      # No explicit side → the light places the shadow (`#auto_sides?`);
      # the resting extents (right 2 / bottom 1) stay stored as the
      # unresolved fallback. An explicitly given side pins manual placement
      # for the whole shadow, and omitted sides keep their resting values —
      # the pre-auto constructor's exact semantics.
      @auto_sides = left.nil? && top.nil? && right.nil? && bottom.nil?
      @left = left unless left.nil?
      @top = top unless top.nil?
      @right = right unless right.nil?
      @bottom = bottom unless bottom.nil?
      case ratio
      in Float64 then self.ratio = ratio
      in Symbol  then self.ratio = ratio
      in Nil
      end
    end

    # Coerces *value* into a `Shadow`.
    def self.from(value)
      case value
      in true
        Shadow.new
      in nil, false
        Shadow.default
      in Shadow
        value
      in Side, Symbol
        # A side, either as a `Side` member (`Side::Right`, `Side::Horizontal`,
        # ...) or as one of the symbol aliases (`:right`, `:horizontal`, ...),
        # turns the named side(s) on at their default extent. Unlike the `Int`
        # arm below this is the *boolean* form — the resolved amounts only say
        # which sides are on, and each on side takes its default extent.
        s = SidedGeometry.sides value
        Shadow.new s[:left] > 0, s[:top] > 0, s[:right] > 0, s[:bottom] > 0
      in Float
        Shadow.new value
      in Int
        # A bare integer sets every side to that width, opacity staying at its
        # default — consistent with `Border`/`Padding`/`Margin`.
        v = value.to_i32
        Shadow.new(v, v, v, v)
      in Tuple(Int32, Int32)
        # CSS 2-value shorthand `{vertical, horizontal}`.
        vh value[0], value[1]
      in Tuple(Int32, Int32, Int32, Int32)
        # CSS 4-value shorthand `{top, right, bottom, left}` (clockwise from
        # top).
        trbl value[0], value[1], value[2], value[3]
      end
    end

    # The same named constructors `Padding`/`Margin`/`Border` get — the side
    # orders (`.ltrb`/`.trbl`/`.vh`) and the per-side/`.all` forms — at
    # `Shadow`'s own resting extents: a bare `.right`/`.horizontal` is a 2-cell
    # band, a bare `.bottom`/`.vertical` a 1-cell one, and `.all` is the two
    # together (`2/1/2/1`), each matching what `.from` gives for the same side.
    # Naming any side pins manual placement — no light auto-placement — so
    # `Shadow.bottom` is a bottom shadow whichever way the scene is lit.
    SidedGeometry.named_constructors 2, 1

    def initialize(@opacity : Float64)
    end

    # Resolves a per-side shadow spec to a width/height: `true` means the
    # side's default extent (*on*), `false`/`nil` means none, and an explicit
    # `Int` is used verbatim.
    private def dim(value : Bool | Int32?, on : Int32) : Int32
      case value
      in true       then on
      in false, nil then 0
      in Int        then value
      end
    end

    # *opacity* is keyword-only: a positional 5th argument here would be
    # ambiguous with the all-defaulted ivar initializer above (both accept
    # `(Int32, Int32, Int32, Int32, Float64)` positionally), so a caller
    # wanting a non-default opacity through this `Bool | Int32?` overload must
    # name it explicitly.
    def initialize(left : Bool | Int32?, top : Bool | Int32?, right : Bool | Int32?, bottom : Bool | Int32?, *, @opacity = @opacity, ratio : (Float64 | Symbol)? = nil)
      @left = dim left, 2
      @top = dim top, 1
      @right = dim right, 2
      @bottom = dim bottom, 1
      case ratio
      in Float64 then self.ratio = ratio
      in Symbol  then self.ratio = ratio
      in Nil
      end
    end
  end
end
