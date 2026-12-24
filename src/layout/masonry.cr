require "./flow"

module Crysterm
  class Layout
    # Masonry / inline flow (blessed's `inline` layout). Children flow
    # left-to-right at their natural widths, wrap to a new row on overflow,
    # then gravitate upward to sit beneath the nearest child on the row above,
    # producing a packed masonry-like arrangement.
    #
    # <!-- widget-examples:capture v1 -->
    # ![Masonry screenshot](../../tests/layout/masonry/masonry.5s.apng)
    # <!-- /widget-examples:capture -->
    class Masonry < Flow
      # Compact, reused snapshot of the previous row: each entry is
      # `{left, bottom}` in interior-local cells, in left-to-right child order.
      # `#settled_top` runs per child but the row above is the same for every
      # child of the current row, so it is scanned/measured once per row (when
      # `@row_key` changes) instead of re-walking + re-testing every previous-row
      # widget for every current-row child (the O(row²) rescan).
      @prev_row = [] of Tuple(Int32, Int32)
      # `{@last_row_index, @row_index}` the snapshot was built for; `{-1, -1}`
      # forces a rebuild. Reset each frame in `#before_flow`, since the same
      # index pair recurs across frames with different rendered rects.
      @row_key = {-1, -1}

      protected def before_flow(container : Widget) : Nil
        @row_key = {-1, -1}
      end

      # Pulls `el` up to rest below the child on the previous row whose left
      # edge is nearest its own, avoiding ragged vertical gaps. *el_left* and
      # *top* are the position `#flow_place` settled on, about to be written.
      protected def settled_top(container : Widget, el : Widget, el_left : Int32, top : Int32, interior : RenderedGeometry) : Int32
        key = {@last_row_index, @row_index}
        if key != @row_key
          rebuild_prev_row container
          @row_key = key
        end

        # Linear scan of the compact snapshot (Int32 tuples, no widget walk or
        # `arrangeable?`/`rendered_geometry` re-test), keeping the tie-break of
        # the *first* previous-row child with minimal `abs(el.left - left)`.
        row = @prev_row
        return top if row.empty?
        best_bottom = 0
        abovea = Int32::MAX
        i = 0
        n = row.size
        while i < n
          entry = row.unsafe_fetch(i)
          abs = (el_left - entry[0]).abs
          if abs < abovea
            abovea = abs
            best_bottom = entry[1]
          end
          i += 1
        end
        # `Math.min` against the row's own top means gravitation can only
        # pull `el` up, never push it below its row-assigned position.
        abovea != Int32::MAX ? Math.min(top, best_bottom) : top
      end

      # Snapshots the previous row (`[@last_row_index, @row_index)`) into
      # `@prev_row` once: for each placed child, its interior-local left edge
      # and the bottom edge to glue successors beneath — from the assigned
      # geometry, as `flow_place` chains, so scrolling doesn't move the pile.
      private def rebuild_prev_row(container : Widget) : Nil
        @prev_row.clear
        each_placed_in_range(container, @last_row_index, @row_index) do |l|
          # `eff_*`: the child was layout-placed this frame, so its effective
          # edges are the layout assignments (Ints by construction).
          left = l.eff_left.as(Int) + l.mleft
          # The outer bottom edge, plus the inter-row gap, which gravitation
          # keeps too. Widened to Int64 and capped like the row cursor, so a
          # pathological extent can't overflow the checked Int32 sum.
          bottom = (l.eff_top.as(Int).to_i64 + l.mtop + occupied_height(l) + l.mbottom + @sp_v).clamp(0_i64, ROW_OFFSET_LIMIT).to_i32
          @prev_row << {left, bottom}
        end
      end
    end
  end
end
