require "base64"
require "./graphics"

module Crysterm
  class Widget
    # Renders an image with the **iTerm2 inline images protocol** (`OSC 1337 ;
    # File=…`): the original, undecoded image file is base64-encoded and sent
    # in-band, and a supporting terminal (iTerm2, WezTerm, Konsole, mintty, …)
    # decodes and draws it at the cursor. The terminal owns the pixels, so this
    # inherits `Media::Graphics`'s redraw/erase lifecycle; re-emitting cells
    # clears the image, so no explicit delete is needed.
    #
    # The protocol carries the encoded file as-is (PNG/JPEG/GIF), so this backend
    # never decodes: `#build_payload` wraps the raw bytes, sized to the widget's
    # box in *cells*.
    #
    # ```
    # img = Widget::Media::Iterm.new file: "pic.png", width: 40, height: 12, parent: window
    # ```
    #
    # <!-- widget-examples:capture v1 -->
    # ![Iterm screenshot](../../../tests/widget/media/iterm/iterm.5s.apng)
    # <!-- /widget-examples:capture -->
    class Media::Iterm < Media::Graphics
      def target_pixels(cols : Int32, rows : Int32) : Tuple(Int32, Int32)
        # Unused (we size in cells), but feeds the payload cache key.
        {cols, rows}
      end

      # The file goes to the terminal as it is.
      protected def remote_needs_bytes? : Bool
        true
      end

      # Wraps the original file bytes in the OSC 1337 sequence, sized to the cell
      # box. iTerm2 draws at the cursor, so the pixel origin is irrelevant.
      protected def build_payload(pw : Int32, ph : Int32, ox : Int32, oy : Int32,
                                  cols : Int32, rows : Int32) : String?
        bytes = raw_bytes
        unless bytes
          # No file to send as it is: an injected bitmap (`#bitmap=`) goes out
          # as a PNG of the current frame, fitted to the box.
          return unless @file.nil?
          bmp = fit_bitmap(cols * cell_pixel_width, rows * cell_pixel_height, transient: true) || return
          bw, bh = Media.dims(bmp)
          return if bw == 0 || bh == 0
          note_opacity bmp
          return piece_payload(bmp, bw, bh, ox, oy, cols, rows)
        end
        # iTerm2 letterboxes within the width×height cell box when
        # preserveAspectRatio=1; Stretch wants it off. Cover/crop isn't
        # expressible in the protocol, so it falls back to preserving aspect.
        par = @fit.stretch? ? 0 : 1
        # Pre-size the builder to the payload's known final size and stream the
        # base64 straight into it (as `Media::Kitty#encode` does), instead of
        # materializing a 4/3-sized `String` first and then copying it in while
        # the builder grows from its 64-byte default in doublings — for a
        # multi-megabyte inline GIF that was two extra full-size copies.
        # `bytes.size` is still read for the `size=` field, before the encode.
        io = String::Builder.new(((bytes.size + 2) // 3) * 4 + 96)
        io << "\e]1337;File=inline=1;size=" << bytes.size \
          << ";width=" << cols << ";height=" << rows \
          << ";preserveAspectRatio=" << par << ':'
        Base64.strict_encode bytes, io
        io << '\a'
        io.to_s
      end

      protected def origin_in_payload? : Bool
        false
      end

      # The terminal stretches the picture over its cells. (Of a file sent as it
      # is the opacity is not known, so its cells are sent as ever.)
      protected def fills_cells?(s : ::Crysterm::Window) : Bool
        true
      end

      # A covered picture is cut into its uncovered parts from the frame
      # fitted at the terminal's pixel size, not at `#target_pixels` (which
      # sizes in cells): each part is a picture of its own.
      protected def piece_canvas_pixels(cols : Int32, rows : Int32) : Tuple(Int32, Int32)
        {cols * cell_pixel_width, rows * cell_pixel_height}
      end

      # One part of a covered picture: its pixels sent as a PNG, stretched over
      # exactly its *cols* × *rows* cells (`preserveAspectRatio=0` — the cut
      # already carries the fit), so the cells stacked over the rest of the
      # picture are never drawn over. A covered animated GIF shows its current
      # frame while covered; iTerm2 animates it again once it is whole.
      protected def piece_payload(bmp : PNGGIF::Bitmap, pw : Int32, ph : Int32, ox : Int32, oy : Int32,
                                  cols : Int32, rows : Int32) : String
        png = PNGGIF.encode_png(bmp)
        String.build(((png.size + 2) // 3) * 4 + 96) do |io|
          io << "\e]1337;File=inline=1;size=" << png.size \
            << ";width=" << cols << ";height=" << rows << ";preserveAspectRatio=0:"
          Base64.strict_encode png, io
          io << '\a'
        end
      end

      # iTerm2 animates an inline GIF itself, so the whole file is transmitted
      # once and no per-frame loop is needed.
      protected def needs_frame_loop? : Bool
        false
      end

      # Unused: `#build_payload` is overridden to skip decoding.
      def encode(bmp : PNGGIF::Bitmap, pw : Int32, ph : Int32, ox : Int32, oy : Int32,
                 cols : Int32, rows : Int32) : String
        raise "Media::Iterm transmits the raw file via #build_payload; #encode is unused"
      end
    end
  end
end
