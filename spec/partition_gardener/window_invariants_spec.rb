require "spec_helper"

RSpec.describe "Date window invariants" do
  let(:origin) { Date.new(2026, 9, 1) }
  let(:finish) { origin.next_month }
  let(:config) do
    PartitionGardener::Templates.sliding_window_monthly(
      table_name: "events", partition_key_column: "occurred_on", conflict_key: %w[id occurred_on]
    )
  end

  def occupant(name, lower, upper)
    PartitionGardener::Plan::Segment.new(name: name, range_start: lower, range_end: upper, kind: :hot_bucket)
  end

  def layout(occupied, hot, upper = finish)
    PartitionGardener::Layout::SlidingWindow.build_segments(
      config: config, active_start: origin, active_end: upper, hot_months: hot, occupied_segments: occupied
    )
  end

  def expect_valid_layout(segments, occupied, upper)
    expect(segments).to include(*occupied)
    expect(segments.map(&:name).uniq.size).to eq(segments.size)
    expect(segments.count { |segment| segment.range_end == :max }).to eq(1)
    segments.each do |segment|
      expect(segment.range_start).to be < segment.range_end unless segment.range_end == :max
    end
    segments.sort_by(&:range_start).each_cons(2) do |left, right|
      expect(left.range_end).to be <= right.range_start
    end
    expect_daily_coverage(segments, upper)
  end

  def expect_daily_coverage(segments, upper)
    # Count membership directly, independent of the planner's bucket traversal.
    counts = (origin...upper).map do |day|
      segments.count { |part| part.range_start <= day && (part.range_end == :max || day < part.range_end) }
    end
    expect(counts.uniq).to eq([1]), "coverage #{counts.inspect} for #{segments.inspect}"
  end

  [false, true].each do |hot|
    it "covers each day once for every single September interval with hot=#{hot}" do
      (origin..finish).to_a.combination(2) do |lower, upper|
        occupied = [occupant("existing", lower, upper)]
        expect_valid_layout(layout(occupied, hot ? [origin] : []), occupied, finish)
      end
    end
  end

  it "preserves two disjoint occupants across boundaries and every hot subset" do
    upper = finish.next_month
    edges = [origin - 2, origin, origin + 1, finish - 1, finish, finish + 1, upper, upper + 1]
    edges.combination(2).to_a.combination(2) do |(a, b), (c, d)|
      next if b > c || b <= origin

      occupied = [occupant("first", a, b), occupant("second", c, d)]
      [[], [origin], [finish], [origin, finish]].each do |hot|
        segments = layout(occupied, hot, upper)
        expect_valid_layout(segments, occupied, upper)
        expect(layout(occupied.reverse, hot.reverse, upper)).to eq(segments)
        expect(segments.last.range_start).to eq([upper, d].max)
        hot.each do |month|
          next if occupied.any? { |part| part.range_start < month.next_month && part.range_end > month }

          expect(segments).to include(occupant(config[:partition_name_format].call(month), month, month.next_month))
        end
      end
    end
  end

  it "keeps a MAXVALUE occupant beginning inside a hot month" do
    occupied = [occupant("overflow", origin + 5, :max)]
    expect_valid_layout(layout(occupied, [origin]), occupied, finish)
  end

  it "rejects a hot name already in use for another range" do
    occupied = [occupant("events_2026_09", finish, finish.next_month)]
    expect { layout(occupied, [origin]) }.to raise_error(ArgumentError, /events_2026_09/)
  end

  it "rejects a custom name that collides with the planned future slot" do
    config[:partition_name_format] = ->(_date) { "events_future" }
    expect { layout([], [origin]) }.to raise_error(ArgumentError, /events_future/)
  end
end
