require "./spec_helper"

include Crysterm

# Stepping the hour of a date/time field on the days the clock changes: an hour
# the zone skips is stepped over in both directions, and the hour an autumn day
# has twice is one step like any other.

private def hours(zone, y, mo, d, from, key, steps)
  s = headless_screen(40, 3)
  location = Time::Location.load(zone)
  te = Widget::DateTimeEdit.new parent: s, left: 0, top: 0,
    date_time: Time.local(y, mo, d, from, 30, 0, location: location)
  3.times { te.handle_key_press kp('\0', Tput::Key::Right) }
  Array.new(steps) do
    te.handle_key_press kp('\0', key)
    te.date_time.day.should eq d
    te.date_time.minute.should eq 30
    te.date_time.hour
  end
end

private UP   = Tput::Key::Up
private DOWN = Tput::Key::Down

describe "hour steps on a daylight-saving change" do
  it "skip the hour missing in spring" do
    hours("America/New_York", 2024, 3, 10, 0, UP, 4).should eq [1, 3, 4, 5]
    hours("America/New_York", 2024, 3, 10, 4, DOWN, 4).should eq [3, 1, 0, 23]
    hours("Europe/Berlin", 2024, 3, 31, 0, UP, 4).should eq [1, 3, 4, 5]
    hours("Europe/Berlin", 2024, 3, 31, 4, DOWN, 4).should eq [3, 1, 0, 23]
  end

  it "wrap past a missing midnight hour within the day" do
    hours("America/Santiago", 2024, 9, 8, 22, UP, 3).should eq [23, 1, 2]
    hours("America/Santiago", 2024, 9, 8, 2, DOWN, 3).should eq [1, 23, 22]
  end

  it "pass the hour repeated in autumn" do
    hours("America/New_York", 2024, 11, 3, 0, UP, 3).should eq [1, 2, 3]
    hours("America/New_York", 2024, 11, 3, 3, DOWN, 3).should eq [2, 1, 0]
    hours("Europe/Berlin", 2024, 10, 27, 1, UP, 3).should eq [2, 3, 4]
    hours("Europe/Berlin", 2024, 10, 27, 4, DOWN, 3).should eq [3, 2, 1]
  end

  it "skip the missing hour in a TimeEdit" do
    s = headless_screen(40, 3)
    location = Time::Location.load("America/New_York")
    te = Widget::TimeEdit.new parent: s, left: 0, top: 0,
      time: Time.local(2024, 3, 10, 1, 30, 0, location: location)
    te.handle_key_press kp('\0', UP)
    te.time.hour.should eq 3
  end
end
