module Crysterm
  module Mixin
    # Shared behavior for fixed-layout, multi-section value editors such as a date
    # (`YYYY-MM-DD`) or time (`HH:MM:SS`) field.
    #
    # Provides an integer `@section` cursor over the value's parts plus the common
    # interaction: select the section under a click/wheel, move between sections
    # with Left/Right, and step the active section with Up/Down or the mouse
    # wheel. Each mouse interaction grabs focus first (like a slider/dropdown) so
    # the keyboard then drives the field.
    #
    # The including widget must define:
    #   * `section_count : Int32`          — number of sections;
    #   * `section_at(x : Int32) : Int32?` — section index under absolute *x*
    #                                        (`nil` when off the field);
    #   * `step(delta : Int32)`            — step the active section by ±1;
    #   * `update_content`                 — repaint, highlighting `@section`.
    # `section_at` is usually a one-liner over `#section_from_columns`, and `step`
    # over `#step_time_field`. The widget may override
    # `on_section_press`/`on_section_wheel` to add behavior, and calls
    # `setup_section_mouse` from its constructor.
    module SectionedField
      # Active section index (which part of the value the keyboard edits).
      @section : Int32 = 0

      # Installs the shared mouse handler. Call from `initialize` after `super`
      # (the keyboard handler is wired by the widget's own `handle KeyPress`).
      #
      # `Mouse` (not `Click`) because only it carries the coordinates used to pick
      # the section under the pointer.
      private def setup_section_mouse : Nil
        on(Crysterm::Event::Mouse) do |e|
          if e.action.wheel_up? || e.action.wheel_down?
            section_interaction(e) do
              on_section_wheel
              step(e.action.wheel_up? ? 1 : -1)
            end
          elsif e.action.down?
            section_interaction(e) { on_section_press }
          end
        end
      end

      # Focuses the field, selects the section under the pointer (*e*.x), runs the
      # interaction-specific *block* (a wheel step, or the press hook), then
      # accepts the event and repaints. Block-yielding, so it allocates no `Proc`.
      private def section_interaction(e : ::Crysterm::Event::Mouse, &) : Nil
        focus
        select_section_at e.x
        yield
        e.accept
        update!
      end

      # Maps an absolute *x* to a section index given each section's inclusive
      # end-column *ends* (ascending; `ends[i]` is the last column belonging to
      # section `i`). Returns `nil` when *x* is left of the field or right of
      # `ends[-1]` (past the text) — `select_section_at` relies on that `nil` to
      # leave the active section untouched on a click past the value.
      private def section_from_columns(x : Int32, ends : Array(Int32)) : Int32?
        # *x* is the mouse event's painted screen coordinate (dispatch
        # hit-tests against the painted rect), so resolve it against the
        # *painted content* origin, not the layout coords — the two diverge when
        # the painted rect is shifted (overflow MoveWidget, edge clipping). Same
        # rule as `Mixin::TrackGeometry#pointer_offset` / `Mixin::CheckMarker`.
        col = x - painted_content_origin[0]
        return if col < 0 || col > ends[-1]
        ends.index { |e| col <= e }
      rescue
        nil
      end

      # Steps one calendar field of *t* by *delta*, wrapping within that field's
      # own range without carrying into the next (year is only clamped to `Time`'s
      # supported 1..9999). The day is then re-clamped to the (possibly shorter)
      # resulting month so the `Time` stays valid. *field* is the absolute
      # component index — 0=year 1=month 2=day 3=hour 4=minute 5=second — so each
      # editor maps its `@section` onto it.
      #
      # This is the raw component arithmetic only: the caller assigns the result
      # through its value setter, which clamps it into the widget's
      # `[@minimum_date_time, @maximum_date_time]` — as Qt's
      # `QDateTimeEditPrivate::stepBy` bounds its own result.
      protected def step_time_field(t : Time, field : Int32, delta : Int32) : Time
        y, mo, d = t.year, t.month, t.day
        h, mi, s = t.hour, t.minute, t.second
        dim = nil
        case field
        when 0 then y = (y + delta).clamp(1, 9999)
        when 1 then mo = Crysterm.wrap_add(mo - 1, delta, 12) + 1
        when 2 then d = Crysterm.wrap_add(d - 1, delta, dim = Time.days_in_month(y, mo)) + 1
        when 3 then h = Crysterm.wrap_add(h, delta, 24)
        when 4 then mi = Crysterm.wrap_add(mi, delta, 60)
        else        s = Crysterm.wrap_add(s, delta, 60)
        end
        # Year/month branches changed y/mo, so recompute days-in-month if unset.
        d = Math.min(d, dim || Time.days_in_month(y, mo))
        # Rebuild in *t*'s own zone, not the machine-local one: the sections are
        # wall-clock components of *t*, so a value stored as UTC (or any fixed
        # offset) must step within that same zone. Building in `Time::Location.local`
        # instead would shift the instant by the zone offset, and when that offset
        # cancels the step (e.g. a UTC value on a +1 machine, 10:00→11:00 == the
        # same instant) the change-guarded setter sees no change and the step
        # silently no-ops.
        stepped = SectionedField.build_time(y, mo, d, h, mi, s, location: t.location)
        return stepped unless field == 3
        # An hour the clock skips that day (a daylight-saving change) is built
        # as one next to it, which may be the hour stepped from: step past it.
        # Bounded, so that no zone can keep it going.
        dir = delta < 0 ? -1 : 1
        3.times do
          break if stepped.hour == h
          h = Crysterm.wrap_add(h, dir, 24)
          stepped = SectionedField.build_time(y, mo, d, h, mi, s, location: t.location)
        end
        stepped
      end

      # Selects the section under absolute *x* (no-op when off the field or
      # already current).
      private def select_section_at(x : Int32) : Nil
        if sec = section_at(x)
          return if sec == @section
          @section = sec
          update_content
        end
      end

      # Moves the section cursor by *delta*, clamped into range.
      private def move_section(delta : Int32) : Nil
        @section = (@section + delta).clamp(0, section_count - 1)
        update_content
      end

      # Handles the shared section keys: Left/Right move the cursor, Up/Down step
      # the active section. Returns whether the key was consumed, so the including
      # `handle_key_press` can layer its own extra keys.
      private def handle_section_key(e : ::Crysterm::Event::KeyPress) : Bool
        case e.key
        when ::Tput::Key::Left  then move_section -1
        when ::Tput::Key::Right then move_section 1
        when ::Tput::Key::Up    then step 1
        when ::Tput::Key::Down  then step -1
        else
          return false
        end
        e.accept
        update!
        true
      end

      # Highlights the active section in place by wrapping `parts[@section]` in
      # `{reverse}…{/reverse}`, guarded to the array bounds, and returns *parts*
      # so the caller can join them with its own separators.
      private def highlight_part(parts : Array(String)) : Array(String)
        if 0 <= @section < parts.size
          parts[@section] = "{reverse}#{parts[@section]}{/reverse}"
        end
        parts
      end

      # Commits a changed value: repaints (highlighting the active section),
      # emits `Event::DateChanged` carrying *value*, and requests a render. Call
      # from the editor's value setter after storing the new value.
      protected def commit_value(value : Time) : Nil
        update_content
        emit Crysterm::Event::DateChanged, value
        update!
      end

      # Builds a `Time` for "now" when no explicit value is given, falling back so
      # construction never raises in headless contexts where `Time.local` is
      # unavailable.
      def self.default_today : Time
        Time.local
      rescue
        Time.utc(2000, 1, 1)
      end

      # Builds a `Time` for the given components in *location* (machine-local by
      # default), falling back to UTC when the zone is unavailable (headless
      # context, missing tzdata). Every constructed date/time must route through
      # here (or carry the same rescue), or a headless context raises from a
      # step/render/setter path — the shared guard behind `#step_time_field` and
      # `Calendar#local_date`. Pass *location* to preserve the zone of a value
      # being stepped (see `#step_time_field`); the default matches
      # `Time.local` for callers that build a fresh machine-local date.
      def self.build_time(y : Int32, mo : Int32, d : Int32, h : Int32 = 0, mi : Int32 = 0, s : Int32 = 0, location : Time::Location = Time::Location.local) : Time
        Time.local(y, mo, d, h, mi, s, location: location)
      rescue
        Time.utc(y, mo, d, h, mi, s)
      end

      # Generates the value getter *name* (returning *ivar*) plus a
      # change-guarded setter *name*= that stores the (optionally *normalize*d)
      # value — clamped into `[@minimum_date_time, @maximum_date_time]`, the
      # bounds `DateTimeEdit` declares — on *ivar* and hands it to
      # `#commit_value`.
      #
      # Generates only the two methods, not an instance-variable type
      # declaration — a macro-generated ivar type declaration inside a mixin can
      # fail to expand cleanly, so each including widget declares its own
      # `@ivar : Time` explicitly.
      macro section_value(name, ivar, normalize = nil)
        def {{ name }} : Time
          {{ ivar }}
        end

        def {{ name }}=(value : Time) : Time
          {% if normalize %}
            v = value.{{ normalize }}
          {% else %}
            v = value
          {% end %}
          v = v.clamp(@minimum_date_time, @maximum_date_time)
          return {{ ivar }} if v == {{ ivar }}
          {{ ivar }} = v
          commit_value {{ ivar }}
          {{ ivar }}
        end
      end

      # Hook run after a press selects a section. Default: nothing.
      protected def on_section_press : Nil
      end

      # Hook run after a wheel selects a section, before stepping. Default:
      # nothing.
      protected def on_section_wheel : Nil
      end
    end
  end
end
