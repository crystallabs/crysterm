module Crysterm
  class Window
    # Overdraw tracking: what the terminal had written over it since the last
    # `Event::Rendered`.
    #
    # A widget whose pixels the terminal owns (`Widget::Media::Graphics`) paints
    # them after the frame's cells are flushed, so they land on top. A backend
    # that emits its graphic only when it changes (Kitty: a separate image layer
    # the cells do not touch in kitty itself) must still emit it again when the
    # terminal may have lost it since the last emit:
    #
    # * the frame wrote cells inside its rectangle — a terminal keeping its
    #   images in the cells (as WezTerm does) erases the picture under every
    #   character written there, and a full re-emission (`#invalidate_region` of
    #   the whole window, done when the terminal's color depth, hyperlink
    #   support or polarity is learned after the first frames, on `#show` and
    #   on `Application#activate`) writes every cell, blanks included;
    # * cells inside it were invalidated (`#invalidate_region`): what the terminal
    #   shows there is not to be relied on;
    # * the surface was wiped (`tput.clear`, whose `ED 2` deletes kitty's
    #   images too, or an erase of whole rows) or scrolled (insert/delete-line
    #   ops), which no cell comparison sees.
    #
    # `#draw` records the runs of columns it wrote, `#invalidate_region` the ones
    # it was given, and the wipes are counted; `#overdrawn?` answers for a
    # rectangle during `Event::Rendered`, after which the record is reset for the
    # next frame.

    # The runs of cells written or invalidated since the last `Event::Rendered`,
    # each a row and its first and last column. Cells left unwritten between two
    # runs of a row are in neither, so a picture between two changing widgets is
    # not taken for written over.
    @_overdraw_runs = [] of {Int32, Int32, Int32}

    # How many times the surface was wiped or scrolled since the last
    # `Event::Rendered`.
    @_overdraw_wipes = 0

    # Whether the terminal may have written over the window rectangle *x*, *y*,
    # *w* × *h* (cells) since the previous `Event::Rendered`: a cell inside it
    # was emitted, or the surface was cleared or scrolled. Meant for
    # `Event::Rendered` listeners that paint outside the cell buffer and skip
    # repainting when nothing changed.
    def overdrawn?(x : Int32, y : Int32, w : Int32, h : Int32) : Bool
      return true if wiped?
      @_overdraw_runs.any? do |(row, lo, hi)|
        y <= row < y + h && lo < x + w && hi >= x
      end
    end

    # Whether the surface itself was wiped or scrolled since the previous
    # `Event::Rendered` (a clear, an erase of whole rows, insert/delete-line
    # ops), as opposed to cells written over parts of it: then `#overdrawn?`
    # is true everywhere, and what the terminal stored with the lost pictures
    # may be gone too (kitty frees an image's data on `ED 2`), so a listener
    # sends a picture whole again rather than placing it once more.
    def wiped? : Bool
      @_overdraw_wipes > 0
    end

    # The rectangles of cells the frame being sent leaves out (`#protect_region`).
    @_protected = [] of Rectangle

    # Keeps the cells of *rect* from being sent with the frame just composed,
    # because the terminal shows something opaque over them that writing them
    # would erase. Meant for `Event::Composited` listeners, and holds for that
    # frame only: a cell that changed while protected stays to be sent, and goes
    # out with the first frame that no longer protects it.
    #
    # `#overdrawn?` tells whether what the cells show may be lost nonetheless (a
    # clear, `#invalidate_region`), for the listener to paint it again.
    def protect_region(rect : Rectangle) : Nil
      @_protected << rect unless rect.empty?
    end

    # Whether any cell of row *y* is protected.
    private def protected_row?(y : Int32) : Bool
      @_protected.any? { |r| r.yi <= y < r.yl }
    end

    private def protected_cell?(x : Int32, y : Int32) : Bool
      @_protected.any? { |r| r.yi <= y < r.yl && r.xi <= x < r.xl }
    end

    # Records that columns *lo*..*hi* of row *y* were written or invalidated.
    @[AlwaysInline]
    private def note_overdraw(y : Int32, lo : Int32, hi : Int32) : Nil
      @_overdraw_runs << {y, lo, hi}
    end

    # Records that the whole surface may have been written over (cleared,
    # rows erased or scrolled) — for every window on the terminal: a sibling
    # sharing it lost its pictures too (kitty frees them on `ED 2`), and must
    # send them whole when it is shown again.
    protected def note_overdraw_all : Nil
      note_wiped
      Window.instances.each do |w|
        w.note_wiped if !w.same?(self) && w.screen.same?(@screen)
      end
    end

    # Records that this window's surface was wiped by a sibling's write.
    protected def note_wiped : Nil
      @_overdraw_wipes += 1
    end

    # Emits `Event::Rendered` and forgets the record its listeners consulted.
    # What they added to it (a clear, an invalidated region) stands for the next
    # frame: a picture painted before it is lost all the same.
    private def deliver_rendered : Nil
      runs = @_overdraw_runs.size
      wipes = @_overdraw_wipes
      emit Crysterm::Event::Rendered
      @_overdraw_runs.shift runs
      @_overdraw_wipes -= wipes
    end
  end
end
