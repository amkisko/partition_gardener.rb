require "spec_helper"

RSpec.describe PartitionGardener::PlanReport do
  let(:config) do
    PartitionGardener::Templates.sliding_window_monthly(
      table_name: "events",
      partition_key_column: "created_at",
      conflict_key: %w[created_at id]
    )
  end

  before do
    PartitionGardener.configure do |configuration|
      configuration.today_resolver = -> { Date.new(2026, 7, 5) }
    end
    allow(PartitionGardener::Connection).to receive_messages(attached_partitions: [], partition_attached?: false, partition_exists?: false, count_rows_in_partition_table: 0, count_rows_in_partition: 0)
  end

  it "serializes plan operations to JSON" do
    report = described_class.build(config)
    payload = JSON.parse(report.to_json)

    expect(payload["table_name"]).to eq("events")
    expect(payload["layout"]).to eq("sliding_window")
    expect(payload["operations"]).to be_an(Array)
    expect(payload["target_segments"]).not_to be_empty
  end

  it "reads heat once per attached source without per-slot attachment probes" do
    names = %w[events_current events_open events_open_2 events_open_3 events_2026_11 events_future]
    children = names.each_with_index.map do |name, index|
      lower = Date.new(2026, 7, 1) >> index
      PartitionGardener::Connection::AttachedPartition.new(name: name, range_start: lower,
        range_end: (name == "events_future") ? :max : lower.next_month, default: false, list_values: nil)
    end
    adapter = double("connection", quote_column_name: "occurred_on")
    allow(PartitionGardener::Connection).to receive_messages(connection: adapter, attached_partitions: children, partition_attached?: true)
    allow(PartitionGardener::Connection).to receive(:quoted_table) { |name| name }
    readings = children.map { |child| [{"bucket" => child.range_start.to_s, "row_count" => (child.range_start.month == 9) ? 2 : 1}] }
    allow(adapter).to receive(:execute).and_return(*readings)
    report = described_class.build(config.merge(split_row_threshold: 2))

    expect(report.hot_buckets).to include(Date.new(2026, 9, 1))
    expect(adapter).to have_received(:execute).exactly(names.size).times
    expect(PartitionGardener::Connection).not_to have_received(:partition_attached?)
  end
end
