module Crysterm
  module Mixin
    # Shared lifecycle for a widget that owns a floating pop-up *child* shown next
    # to it — a drop-down list, a calendar, … Centralizes the open flag,
    # showing/raising/focusing the pop-up, the modal input grab, the
    # outside-click watcher that dismisses it, the grab region, and teardown.
    #
    # The including widget:
    #   * defines `#popup_widget : Widget?` — its current pop-up (or `nil`);
    #   * defines `#hide_popup` — the dismiss path; the outside-click watcher
    #     calls it, and it should call `#teardown_popup` then do any
    #     widget-specific cleanup (e.g. refocusing itself);
    #   * builds and positions the pop-up, then calls `#present_popup`;
    #   * calls `#teardown_popup_on_destroy` from its own `#destroy`.
    module Popup
      @open = false
      # Grab + outside-press-watcher lifecycle. The `@open` flag and
      # `focus_popup:` focus policy stay here — they're the owner's business.
      @dismiss : ::Crysterm::Overlay::DismissSession?

      # Whether the `Event::Detached` teardown is installed (once, on first open).
      @popup_detach_wired = false

      # NOTE: `#popup_widget` is left duck-typed rather than `abstract def`, which
      # trips a codegen crash when included by more than one widget.

      # Whether the pop-up is open.
      def open? : Bool
        @open
      end

      # Toggles the pop-up: closes it when open, opens it otherwise. Dispatches to
      # the including widget's own `#show_popup`/`#hide_popup` (duck-typed, like
      # `#popup_widget`).
      def toggle_popup
        @open ? hide_popup : show_popup
      end

      # Shows *pop* as the modal pop-up: raises it, optionally focuses it, grabs
      # input (so other widgets stop reacting to the pointer), and installs the
      # outside-click watcher that calls `#hide_popup`. The caller positions *pop*
      # first. Pass `focus_popup: false` to keep focus on the owner (e.g. an
      # editable combo that keeps filtering as you type).
      protected def present_popup(pop : ::Crysterm::Widget, focus_popup : Bool = true) : Nil
        # The pop-up is a window child, so it would stay up after its owner
        # leaves the window.
        unless @popup_detach_wired
          @popup_detach_wired = true
          on(::Crysterm::Event::Detached) { teardown_popup }
        end
        @open = true
        pop.show
        pop.to_front
        pop.focus if focus_popup
        # Modal grab + "click-away to dismiss". Recreated on each open so the
        # session stays bound to the current window across a re-attach.
        s = ::Crysterm::Overlay::DismissSession.new(
          window, grab_owner: self,
          inside: ->(x : Int32, y : Int32) { grab_contains?(x, y) }) { hide_popup }
        s.open
        @dismiss = s
        update!
      end

      # Hides the pop-up and releases the grab and outside-click watcher. Returns
      # whether it had been open, so `#hide_popup` can early-return when it wasn't.
      protected def teardown_popup : Bool
        return false unless @open
        @open = false
        @dismiss.try &.close
        popup_widget.try &.hide
        update!
        true
      end

      # Modal grab region: this widget plus its pop-up.
      def grab_contains?(x : Int32, y : Int32) : Bool
        return true if contains_point?(x, y)
        (pop = popup_widget) ? pop.contains_point?(x, y) : false
      end

      # Detaches + destroys the pop-up and removes the watcher. Call from the
      # including widget's `#destroy` (before `super`).
      protected def teardown_popup_on_destroy : Nil
        # Destroy can run without a prior `#hide_popup`, which would leave the dead
        # widget in `@grabs` — keeping `Window#popup_grab_active?` true and routing presses
        # to it. The session's `#close` is idempotent and holds its own window
        # reference, so releasing here is always safe.
        @open = false
        @dismiss.try &.close
        ::Crysterm::Widget.destroy_satellite popup_widget
      end
    end
  end
end
