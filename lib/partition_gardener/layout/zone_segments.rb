module PartitionGardener
  module Layout
    module ZoneSegments
      module_function

      def build_filler_and_hot_segments(table_name:, hot_buckets:, active_start:, active_end:, hot_bucket_name:, bucket_end:, occupied_segments: [], buckets: nil)
        candidates = buckets ? buckets.intersection(hot_buckets) : hot_buckets.uniq
        occupants = occupied_segments.sort_by(&:range_start)
        # A partial occupant takes precedence over a whole-bucket heat split.
        dedicated = candidates.filter_map do |bucket|
          next unless bucket >= active_start && bucket < active_end

          upper = bucket_end.call(bucket)
          occupant = occupants.bsearch { |part| part.range_end == :max || part.range_end > bucket }
          next if occupant && occupant.range_start < upper

          Plan::Segment.new(name: hot_bucket_name.call(bucket), range_start: bucket, range_end: upper, kind: :hot_bucket)
        end
        fixed = dedicated.empty? ? occupants : (occupants + dedicated).sort_by(&:range_start)
        segments = fill_gaps(table_name, active_start, active_end, fixed)
        names = Set.new
        segments.each do |part|
          raise ArgumentError, "duplicate partition name #{part.name}" unless names.add?(part.name)
        end
        segments
      end

      def fill_gaps(table_name, active_start, active_end, fixed)
        segments = []
        cursor = active_start
        open_index = 0

        fixed.each do |part|
          gap_end = [active_end, part.range_start].min
          if cursor < gap_end
            open_index += 1 unless cursor == active_start
            segments << filler(table_name, cursor, gap_end, open_index)
          end
          segments << part
          cursor = part.range_end
          return segments if cursor == :max
        end

        if cursor < active_end
          open_index += 1 unless cursor == active_start
          segments << filler(table_name, cursor, active_end, open_index)
        end
        segments << Plan::Segment.new(
          name: Naming.future_partition_name(table_name),
          range_start: [cursor, active_end].max,
          range_end: :max,
          kind: :future
        )
      end

      def filler(table_name, lower, upper, index)
        name = case index
        when 0 then Naming.current_partition_name(table_name)
        when 1 then Naming.open_partition_name(table_name)
        else "#{table_name}_open_#{index}"
        end
        Plan::Segment.new(name: name, range_start: lower, range_end: upper, kind: :filler)
      end
    end
  end
end
