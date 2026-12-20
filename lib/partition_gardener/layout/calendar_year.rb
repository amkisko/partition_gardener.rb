module PartitionGardener
  module Layout
    class CalendarYear
      DEFAULT_ACTIVE_YEARS = Strategy::DateRange::DEFAULT_ACTIVE_YEARS

      class << self
        def active_end(active_start:, active_years: DEFAULT_ACTIVE_YEARS)
          DateCalendar.add_years(active_start, active_years)
        end

        def build_segments(config:, active_start:, active_end:, hot_years:, occupied_segments: [])
          SlidingWindow.build_segments(
            config: config.merge(bucket: :year),
            hot_months: hot_years,
            active_start: active_start,
            active_end: active_end,
            occupied_segments: occupied_segments
          )
        end
      end
    end
  end
end
