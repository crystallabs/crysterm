# Replacing the rows of a long list with a single one: every leftover row box is
# removed from the end of the list's children.
#
#   crystal run --release benchmarks/list-shrink.cr
require "../src/crysterm"

alias CT = Crysterm
alias CW = CT::Widgets

window = CT::Window.new input: IO::Memory.new, output: IO::Memory.new, error: IO::Memory.new,
  width: 80, height: 24

{1_000, 4_000, 16_000}.each do |n|
  rows = Array.new(n) { |i| "row #{i}" }
  best = Time::Span::MAX
  5.times do
    list = CW::List.new parent: window, width: 40, height: 20, items: rows
    GC.collect
    best = Math.min best, Time.measure { list.items = ["only"] }
    list.destroy
  end
  puts "#{n} rows -> 1: #{best.total_milliseconds.round(2)} ms"
end
