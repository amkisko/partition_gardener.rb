module PartitionGardener
  module Layout
    module OccupiedWindow
      module_function

      def plan_segments(config:, window:, hot_buckets:, year_bucket:, tail_slot:)
        occupied_segments = segments(table_name: config[:table_name], window: window, tail_slot: tail_slot)
        layout_kwargs = {
          config: config,
          active_start: window[:start],
          active_end: window[:end],
          occupied_segments: occupied_segments
        }

        if year_bucket
          CalendarYear.build_segments(**layout_kwargs, hot_years: hot_buckets)
        else
          SlidingWindow.build_segments(**layout_kwargs, hot_months: hot_buckets)
        end
      end

      def segments(table_name:, window:, tail_slot:)
        Connection.attached_partitions(table_name).filter_map do |partition|
          next if partition.default
          next if tail_slot.call(partition.name)
          next unless overlap?(partition, window)

          Plan::Segment.new(
            name: partition.name,
            range_start: partition.range_start,
            range_end: partition.range_end,
            kind: :hot_bucket
          )
        end
      end

      def overlap?(partition, window)
        return false unless partition.range_start.is_a?(Date)
        return false if partition.range_end.nil?
        return true if partition.range_end == :max
        return true if partition.range_end > window[:end]

        partition.range_start < window[:end] && partition.range_end > window[:start]
      end
    end
  end
end
