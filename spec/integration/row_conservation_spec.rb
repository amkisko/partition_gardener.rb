require "spec_helper"

RSpec.describe "Row conservation", :integration do
  include PartitionGardener::Integration::Fixtures

  let(:table_name) { unique_table_name }
  let(:database) { PartitionGardener::Integration::Database }
  let(:connection) { database.connection }
  let(:today) { Date.new(2026, 9, 9) }

  before do
    database.configure_gardener!(today: today)
    register_sliding_window!(table_name, today: today, active_months: 1)
    connection.execute(<<~SQL)
      CREATE TABLE #{table_name} (id int, occurred_on date, payload text, PRIMARY KEY (id, occurred_on))
        PARTITION BY RANGE (occurred_on);
      CREATE TABLE #{table_name}_default PARTITION OF #{table_name} DEFAULT;
    SQL
  end

  after do
    drop_table_cascade!(table_name)
    drop_table_cascade!("#{table_name}_rebalance_staging")
  end

  def rows(name = table_name)
    connection.select_rows("SELECT * FROM #{name} ORDER BY id, occurred_on")
  end

  it "subtracts only expired archive keys and only on explicit retention apply" do
    connection.execute(<<~SQL)
      CREATE TABLE #{table_name}_2025_08 PARTITION OF #{table_name}
        FOR VALUES FROM ('2025-08-01') TO ('2025-09-01');
      CREATE TABLE #{table_name}_2025_09 PARTITION OF #{table_name}
        FOR VALUES FROM ('2025-09-01') TO ('2025-10-01');
      INSERT INTO #{table_name} VALUES (1, '2025-08-31', 'expired'), (2, '2025-09-01', 'cutoff'), (3, '2026-09-09', 'active');
    SQL
    original = rows
    [false, true, true].each do |apply|
      PartitionGardener::Registry.register_template(:sliding_window_monthly,
        table_name: table_name, partition_key_column: "occurred_on", conflict_key: %w[id occurred_on],
        active_months: 1, retention_months: 12, retention_apply: apply)
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
      expect(rows).to eq(apply ? original.drop(1) : original)
    end
  end

  %i[transaction session].each do |mode|
    it "preserves keys and payloads across a future gap under #{mode} locking" do
      PartitionGardener.configuration.advisory_lock_mode = mode
      connection.execute(<<~SQL)
        CREATE TABLE #{table_name}_current PARTITION OF #{table_name}
          FOR VALUES FROM ('2026-09-01') TO ('2026-10-01');
        CREATE TABLE #{table_name}_november PARTITION OF #{table_name}
          FOR VALUES FROM ('2026-11-01') TO ('2026-12-01');
        CREATE TABLE #{table_name}_future PARTITION OF #{table_name}
          FOR VALUES FROM ('2026-12-01') TO (MAXVALUE);
        INSERT INTO #{table_name} VALUES (1, '2026-10-16', 'gap'), (1, '2026-11-01', 'boundary');
      SQL
      original = rows
      expect(PartitionGardener.plan(table_name: table_name).changed).to be(false)

      2.times do
        result = PartitionGardener.run!(table_name: table_name)
        expect(rows).to eq(original)
        expect(result.tables.first.rows_moved).to eq(0)
        expect(rows(default_name(table_name))).to eq([original.first])
      end
    end
  end

  it "never treats a row in a nested source as a separate destination copy" do
    connection.execute(<<~SQL)
      CREATE TABLE #{table_name}_branch PARTITION OF #{table_name}
        FOR VALUES FROM ('2026-09-01') TO ('2026-10-01') PARTITION BY LIST (id);
      CREATE TABLE #{table_name}_leaf PARTITION OF #{table_name}_branch DEFAULT;
      INSERT INTO #{table_name} VALUES (1, '2026-09-01', 'only copy');
    SQL
    original = rows
    expect {
      PartitionGardener::Executor.new.move_all_rows_to_parent!(table_name, "#{table_name}_branch", %w[id occurred_on])
    }.to raise_error(PartitionGardener::UnmovedRowsRemaining)
    expect(rows).to eq(original)
  end

  it "keeps all keys through a new plan and exposes the applied bounds immediately" do
    connection.execute(<<~SQL)
      CREATE TABLE #{table_name}_partial PARTITION OF #{table_name}
        FOR VALUES FROM ('2026-09-10') TO ('2026-09-20');
      INSERT INTO #{table_name} SELECT day, date '2026-09-01' + day, day::text FROM generate_series(0, 29) day;
    SQL
    original = rows
    2.times do
      PartitionGardener.run!(table_name: table_name)
      expect(rows).to eq(original)
      expect(rows(default_name(table_name))).to be_empty
      expect(PartitionGardener.plan(table_name: table_name).changed).to be(false)
    end
    PartitionGardener.configuration.today_resolver = -> { today.next_month }
    PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    expect(rows).to eq(original)
    expect(rows("#{table_name}_partial")).to eq(original[9...19])
  end

  it "keeps a full batch per gap and archives eligible keys across window changes" do
    PartitionGardener::Registry.register_template(:sliding_window_monthly,
      table_name: table_name, partition_key_column: "occurred_on", conflict_key: %w[id occurred_on],
      active_months: 1, move_batch_size: 37)
    connection.execute(<<~SQL)
      CREATE TABLE #{table_name}_november PARTITION OF #{table_name}
        FOR VALUES FROM ('2026-11-01') TO ('2026-12-01');
      INSERT INTO #{table_name}
        SELECT id, day, repeat(id::text, 8)
        FROM generate_series(1, 257) id
        CROSS JOIN (VALUES (date '2026-09-30'), (date '2026-10-01'), (date '2026-11-01')) dates(day);
    SQL
    original = rows
    [today, today, today.next_month, today.next_month].each do |date|
      PartitionGardener.configuration.today_resolver = -> { date }
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
      expect(rows).to eq(original)
      expect(rows(default_name(table_name)).size).to eq((date == today) ? 257 : 0)
    end
  end
end
