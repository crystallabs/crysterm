require "./spec_helper"

# A fit that crops the picture (`Fit::Cover`, `Fit::None` larger than the box)
# samples only the part that shows. That part must be, pixel for pixel, the
# middle of the whole picture resampled to its laid-out size, and its cost must
# follow the box, not the layout: an elongated picture covering a box is laid
# out hundreds of times larger than it.

private alias FMedia = Crysterm::Widget::Media

private def fw_src(w : Int32, h : Int32) : PNGGIF::Bitmap
  Array.new(h) { |y| Array.new(w) { |x| PNGGIF::Pixel.new((x * 7) % 256, (y * 11) % 256, (x + y) % 256, 255) } }
end

# *src* resampled whole to *dw*x*dh*, seen through a *bw*x*bh* window with the
# picture's top-left at (*ox*, *oy*).
private def fw_expected(png, src, dw, dh, bw, bh, ox, oy) : PNGGIF::Bitmap
  whole = png.create_cellmap(src, cmwidth: dw, cmheight: dh, cell_aspect: 1.0)
  Array.new(bh) do |y|
    Array.new(bw) do |x|
      sx = x - ox
      sy = y - oy
      0 <= sx < dw && 0 <= sy < dh ? whole[sy][sx] : PNGGIF::Pixel.new(0, 0, 0, 0)
    end
  end
end

describe "Media::Fitting.compose of a cropped picture" do
  it "shows the middle of the picture laid out whole (Cover)" do
    [{7, 90}, {90, 7}, {33, 31}, {200, 3}].each do |(w, h)|
      src = fw_src w, h
      png = PNGGIF::PNG.from_frames([{src, 0}], w, h)
      [{40, 25}, {25, 40}, {13, 13}].each do |(bw, bh)|
        dw, dh, ox, oy = FMedia::Fit::Cover.layout(bw, bh, w, h)
        got = FMedia::Fitting.compose(png, src, bw, bh, FMedia::Fit::Cover, 1.0, pixel_box: true)
        (got == fw_expected(png, src, dw, dh, bw, bh, ox, oy)).should be_true
      end
    end
  end

  it "shows the middle of the picture's cell footprint (None)" do
    [{60, 80}, {9, 200}, {5, 4}].each do |(w, h)|
      src = fw_src w, h
      png = PNGGIF::PNG.from_frames([{src, 0}], w, h)
      cols, rows, sub_w, sub_h = 20, 10, 2, 4
      dw = w * sub_w
      dh = {(h / Crysterm::CSS::Length.cell_aspect_ratio).round.to_i, 1}.max * sub_h
      bw = cols * sub_w
      bh = rows * sub_h
      ox = (((bw - dw) // 2) / sub_w).round.to_i * sub_w
      oy = (((bh - dh) // 2) / sub_h).round.to_i * sub_h
      got = FMedia::Fitting.compose(png, src, bw, bh, FMedia::Fit::None, 1.0, sub_w, sub_h)
      (got == fw_expected(png, src, dw, dh, bw, bh, ox, oy)).should be_true
    end
  end

  it "allocates in proportion to the box" do
    src = fw_src 1, 600
    png = PNGGIF::PNG.from_frames([{src, 0}], 1, 600)
    before = GC.stats.total_bytes
    FMedia::Fitting.compose(png, src, 200, 100, FMedia::Fit::Cover, 1.0, pixel_box: true)
    (GC.stats.total_bytes - before).should be < 1_000_000
  end

  it "lays out a picture too elongated for its scaled length to fit an Int32" do
    FMedia::Fit::Cover.layout(4000, 100, 1, 3_000_000)[1].should be > 100
    FMedia::Fit::Cover.layout(100, 4000, 3_000_000, 1)[0].should be > 100
  end
end
