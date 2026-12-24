require "benchmark"
require "../lib/term_colors/src/term_colors"

# `TermColors#match` (reached from `Colors.sgr_color_to` on non-TrueColor
# terminals) finds the nearest 256-color palette index. A small cache serves
# repeated colors; on a miss the index is computed from a few candidates
# instead of scanning all 256 `HI2RGB` entries. Checks:
#  (a) `x ** 2` vs `x * x` in the distance metric, and
#  (b) `match` on a cache hit and on a miss, vs a full palette scan.
#
# Run:  crystal run --release benchmarks/term-colors-match.cr

include TermColors

def dist_pow(r1, g1, b1, r2, g2, b2)
  ((30 * (r1 - r2))**2) + ((59 * (g1 - g2))**2) + ((11 * (b1 - b2))**2)
end

def dist_mul(r1, g1, b1, r2, g2, b2)
  dr = 30 * (r1 - r2); dg = 59 * (g1 - g2); db = 11 * (b1 - b2)
  (dr * dr) + (dg * dg) + (db * db)
end

Benchmark.ips do |x|
  x.report("color_distance  **2") { dist_pow(12, 34, 56, 200, 100, 50) }
  x.report("color_distance  x*x") { dist_mul(12, 34, 56, 200, 100, 50) }
end

# Reference: the full palette scan that `match` avoids.
def scan(r, g, b)
  best = Int32::MAX
  idx = 0
  TermColors::HI2RGB.each_with_index do |c, i|
    diff = color_distance(r, g, b, c[0], c[1], c[2])
    if diff < best
      best = diff
      idx = i
    end
  end
  idx
end

# Many more distinct colors than the cache holds, so cycling through them
# practically always misses.
COLORS = Array.new(1 << 18) { |i| rgb_channels((i &* 0x9E3779B1_u32) & 0xffffff) }

pos = 0
sink = 0 # keeps the results in use, so the calls aren't optimized away
Benchmark.ips do |x|
  x.report("match (cache hit)") { sink &+= match(12, 34, 56) }
  x.report("match (cache miss)") do
    r, g, b = COLORS.unsafe_fetch(pos = (pos + 1) & (COLORS.size - 1))
    sink &+= match(r, g, b)
  end
  x.report("full palette scan") do
    r, g, b = COLORS.unsafe_fetch(pos = (pos + 1) & (COLORS.size - 1))
    sink &+= scan(r, g, b)
  end
end
puts sink
