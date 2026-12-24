require "./abstract_button"
require "./menu"

module Crysterm
  class Widget
    # Compact action button, modeled after Qt's `QToolButton`.
    #
    # Like `Button` it activates on Space/Enter or a click, but adds two
    # features that set a tool button apart from a plain push button:
    #
    # * **A default `Action`** (`#default_action=`, Qt's `setDefaultAction`). When set,
    #   the button shows the action's text and, on activation, triggers the
    #   action (emitting its `Event::Triggered`) in addition to its own
    #   `Event::Clicked`. The same `Action` can drive a menu entry and a toolbar
    #   button at once, keeping them in sync. A disabled action is not triggered.
    #
    # * **A popup `Menu`** (`#menu=`, Qt's `setMenu`). How it opens depends on
    #   `#popup_mode`:
    #     - `InstantPopup`    — activating opens the menu (no press is emitted).
    #     - `MenuButtonPopup` — activating triggers the action/press as usual; the
    #       menu opens with the Down key (the `▾` indicator hints at it). This is
    #       the default.
    #     - `DelayedPopup`    — treated like `MenuButtonPopup`, since a terminal
    #       has no press-and-hold gesture.
    #
    # `#auto_raise?` mirrors Qt's flat-until-hovered appearance; stored and
    # exposed for CSS/styling. Push/activation behavior is inherited from
    # `AbstractButton`, as in Qt where `QToolButton` and `QPushButton` are both
    # `QAbstractButton`s.
    #
    # <!-- widget-examples:capture v1 -->
    # ![ToolButton screenshot](../../tests/widget/tool_button/tool_button.5s.apng)
    # <!-- /widget-examples:capture -->
    class ToolButton < AbstractButton
      # How a `#menu` is summoned (see the class docs).
      enum PopupMode
        DelayedPopup
        MenuButtonPopup
        InstantPopup
      end

      # The popup behaviour for this button's `#menu`.
      property popup_mode : PopupMode = PopupMode::MenuButtonPopup

      # Flat appearance until focused/hovered (Qt's `QToolButton#autoRaise`).
      property? auto_raise : Bool = false

      @default_action : Action?
      @action_watch = ::Crysterm::Subscriptions.new
      # The action text last put on the button (see `#mirror_action_text`).
      @action_text : String?
      @menu : Menu?
      # Wheel-cycling position over the menu's activatable actions.
      @menu_index : Int32 = 0
      # Whether `@menu` is up as a popup (between its `AboutToShow` and
      # `AboutToHide`), as opposed to merely visible — a menu is visible from
      # construction until something hides it.
      @menu_popped = false
      @menu_watch = ::Crysterm::Subscriptions.new

      def initialize(
        default_action : Action? = nil,
        menu : Menu? = nil,
        auto_raise : Bool = false,
        popup_mode : PopupMode = PopupMode::MenuButtonPopup,
        **button,
      )
        super **button

        # Like `Button`, a tool button activates on a click anywhere on it.
        on Crysterm::Event::Click, ->handle_click(Crysterm::Event::Click)

        @auto_raise = auto_raise
        @popup_mode = popup_mode
        # Assign through the setters (after `super`, so `set_content` works) to
        # pick up the label mirroring and the `▾` indicator.
        menu.try { |m| self.menu = m }
        default_action.try { |a| self.default_action = a }

        # Mouse wheel cycles through the menu's actions, triggering each in turn.
        on(Crysterm::Event::Mouse) do |e|
          next unless m = @menu
          if e.action.wheel_down?
            cycle_menu m, 1
            e.accept
          elsif e.action.wheel_up?
            cycle_menu m, -1
            e.accept
          end
        end
      end

      # The button's label, without the `▾` indicator (which `#content` carries
      # but is chrome, not label — `AbstractButton#text`).
      def text : String
        c = content
        s = dropdown_indicator_suffix
        (!s.empty? && c.ends_with?(s)) ? c[0...-s.size] : c
      end

      # :ditto:
      def text=(value : String) : String
        set_content with_indicator(value)
        update!
        value
      end

      # The default action, or `nil`.
      def default_action : Action?
        @default_action
      end

      # Sets (or clears) the default action, mirroring its text onto the button
      # now and whenever it changes.
      def default_action=(a : Action?) : Action?
        # Idempotent: re-assigning the same action would re-stamp identical
        # content and request a needless repaint.
        return a if a == @default_action
        @default_action = a
        @action_text = nil
        @action_watch.off
        a.try do |act|
          mirror_action_text act
          @action_watch.on(act, ::Crysterm::Event::Changed) { mirror_action_text act }
        end
        a
      end

      # Puts *action*'s text, its `&` mnemonic marker resolved away, on the
      # button. Only when that text is new: the action's other changes leave a
      # label the application set over it alone.
      private def mirror_action_text(action : Action) : Nil
        label = ::Crysterm::Mnemonic.parse(action.text)[0]
        return if label.empty? || label == @action_text
        @action_text = label
        self.text = label
      end

      # The popup menu, or `nil`.
      def menu : Menu?
        @menu
      end

      # Attaches (or clears) the popup menu, refreshing the `▾` indicator.
      def menu=(m : Menu?) : Menu?
        # Idempotent: same menu → same indicator → no repaint needed.
        return m if m == @menu
        @menu = m
        # Count the button itself as "inside" the open menu's modal grab, so a
        # click on the button while the menu is open is *not* a click-away that
        # auto-dismisses it. Instead the click reaches `#handle_click` and toggles it
        # shut — otherwise the outside-dismiss closes it and the same click
        # reopens it.
        @menu_watch.off
        @menu_popped = false
        m.try do |mm|
          mm.treat_as_inside { |x, y| contains_point? x, y }
          @menu_watch.on(mm, ::Crysterm::Event::AboutToShow) { @menu_popped = true }
          @menu_watch.on(mm, ::Crysterm::Event::AboutToHide) { @menu_popped = false }
        end
        # Re-stamp the current label so attaching/clearing a menu adds/removes
        # the `▾`.
        self.text = text
        m
      end

      # The menu and the action outlive the button; drop the handlers watching
      # them.
      def destroy
        @action_watch.off
        @menu_watch.off
        super
      end

      # Opens the popup menu directly below the button (no-op without a menu or
      # while not laid out on a window).
      def show_menu : Nil
        m = @menu
        return unless m
        return unless window?
        # Anchor on the button's *painted* rect (`Widget#painted_rect`), not
        # its layout coords: inside a scrolled/child_base ancestor the two
        # diverge by the ancestor's scroll base, and the menu (a window child)
        # is painted exactly where we put it — so layout coords would drop it
        # detached from the visible button. Mirrors MenuBar#menu_y.
        r = painted_rect
        m.popup r.x, r.y + r.height
      end

      def click
        # InstantPopup: the whole button is the menu drop-down — open it
        # instead of emitting a press / triggering the action.
        if @menu && @popup_mode.instant_popup?
          focus
          show_menu
          return
        end

        super # focus, emit Press, toggle if checkable

        # Fire the bound action too (Qt's default-action behaviour).
        @default_action.try do |a|
          a.trigger if a.enabled?
        end
      end

      # A click anywhere on the button toggles its popup menu: the whole surface
      # is the drop-down affordance. This is the only mouse route to the menu;
      # a bound `default_action:` stays reachable from the keyboard (Space/Enter run the
      # action, Down opens the menu). A menu-less button just activates.
      # (`handle_*`, not `on_*` — see `AbstractButton#handle_click`.)
      def handle_click(e)
        if (m = @menu)
          if @menu_popped && m.visible?
            m.hide_popup
          else
            focus
            show_menu
          end
        else
          click
        end
      end

      def handle_key_press(e)
        # Down summons the menu in the (default) MenuButtonPopup/DelayedPopup
        # modes, where activation is reserved for the action/press.
        if @menu && !@popup_mode.instant_popup? && e.key == Tput::Key::Down
          e.accept
          focus
          show_menu
          return
        end
        super
      end

      # Cycles the wheel position over the menu's activatable (non-separator,
      # enabled, non-submenu) actions and triggers the one landed on.
      private def cycle_menu(m : Menu, delta : Int32) : Nil
        acts = m.actions.select { |a| !a.separator? && a.enabled? && !a.menu? }
        return if acts.empty?
        # Crystal's `%` with a positive divisor is always non-negative, so a
        # negative delta wraps correctly with no extra guard.
        @menu_index = (@menu_index + delta) % acts.size
        acts[@menu_index].trigger
      end

      # Appends the popup indicator (` ▾`, the shared `#dropdown_indicator_suffix`)
      # to *label* when a menu is attached.
      private def with_indicator(label : String) : String
        @menu ? "#{label}#{dropdown_indicator_suffix}" : label
      end
    end
  end
end
