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
    # * the surface was wiped (`tput.clear`, whose `ED 2` deletes kitty's
    #   images too, or an erase of whole rows) or scrolled (insert/delete-line
    #   ops), which no cell comparison sees.
    #
    # `#draw` records the runs of columns it wrote; the wipes set a flag;
    # `#overdrawn?` answers for a rectangle during `Event::Rendered`, after which
    # the record is reset for the next frame.

    # The runs of cells `#draw` wrote since the last `Event::Rendered`, each a
    # row and its first and last column. Cells left unwritten between two runs
    # of a row are in neither, so a picture between two changing widgets is not
    # taken for written over.
    @_overdraw_runs = [] of {Int32, Int32, Int32}

    # Whether the surface was wiped or scrolled since the last `Event::Rendered`.
    @_overdraw_all = false

    # Whether the terminal may have written over the window rectangle *x*, *y*,
    # *w* × *h* (cells) since the previous `Event::Rendered`: a cell inside it
    # was emitted, or the surface was cleared or scrolled. Meant for
    # `Event::Rendered` listeners that paint outside the cell buffer and skip
    # repainting when nothing changed.
    def overdrawn?(x : Int32, y : Int32, w : Int32, h : Int32) : Bool
      return true if @_overdraw_all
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
      @_overdraw_all
    end

    # Records that `#draw` wrote columns *lo*..*hi* of row *y*.
    @[AlwaysInline]
    private def note_overdraw(y : Int32, lo : Int32, hi : Int32) : Nil
      @_overdraw_runs << {y, lo, hi}
    end

    # Records that the whole surface may have been written over (cleared,
    # rows erased or scrolled) — for every window on the terminal: a sibling
    # sharing it lost its pictures too (kitty frees them on `ED 2`), and must
    # send them whole when it is shown again.
    protected def note_overdraw_all : Nil
      @_overdraw_all = true
      Window.instances.each do |w|
        w.note_wiped if !w.same?(self) && w.screen.same?(@screen)
      end
    end

    # Records that this window's surface was wiped by a sibling's write.
    protected def note_wiped : Nil
      @_overdraw_all = true
    end

    # Forgets the record, once `Event::Rendered` has been delivered.
    private def reset_overdraw : Nil
      @_overdraw_all = false
      @_overdraw_runs.clear
    end
  end
end
