require "spec_helper"

RSpec.describe "Rebalance recovery", :integration do
  include PartitionGardener::Integration::Fixtures

  let(:database) { PartitionGardener::Integration::Database }
  let(:connection) { database.connection }
  let(:table_name) { unique_table_name }
  let(:staging) { "#{table_name}_rebalance_staging" }
  let(:today) { Date.new(2026, 9, 9) }

  before do
    database.configure_gardener!(today: today)
    PartitionGardener.configure do |config|
      config.advisory_lock_mode = :session
      config.run_record_store = PartitionGardener::SqlRunRecordStore.new
    end
    PartitionGardener::Registry.register_template(:sliding_window_monthly,
      table_name: table_name, partition_key_column: "occurred_on", conflict_key: %w[id occurred_on],
      active_months: 1, move_batch_size: 2)
    connection.execute(<<~SQL)
      CREATE TABLE #{table_name} (id int, occurred_on date, PRIMARY KEY (id, occurred_on))
        PARTITION BY RANGE (occurred_on);
      CREATE TABLE #{table_name}_default PARTITION OF #{table_name} DEFAULT;
      INSERT INTO #{table_name} SELECT id, '2026-09-08' FROM generate_series(1, 5) id;
    SQL
  end

  after do
    drop_table_cascade!(table_name)
    drop_table_cascade!(staging)
    PartitionGardener::RunRecord.clear(table_name)
  end

  def interrupt_at(id)
    connection.execute(<<~SQL)
      CREATE OR REPLACE FUNCTION pg_temp.interrupt_move() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN IF NEW.id = #{id} THEN RAISE EXCEPTION 'injected stop'; END IF; RETURN NEW; END;
      $$;
      CREATE TRIGGER stop_move BEFORE INSERT ON #{table_name}
        FOR EACH ROW EXECUTE FUNCTION pg_temp.interrupt_move();
    SQL
    expect {
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    }.to raise_error(ActiveRecord::StatementInvalid, /injected stop/)
    connection.execute("DROP TRIGGER stop_move ON #{table_name}")
    PartitionGardener.configuration.run_record_store = PartitionGardener::SqlRunRecordStore.new
  end

  def keys(name)
    connection.select_rows("SELECT id, occurred_on FROM #{name} ORDER BY id")
  end

  it "keeps a source attached when transfer to staging fails midway" do
    current = current_name(table_name)
    connection.execute(<<~SQL)
      CREATE TABLE #{current} PARTITION OF #{table_name}
        FOR VALUES FROM ('2026-08-01') TO ('2026-09-01');
      INSERT INTO #{table_name} SELECT id, '2026-08-08' FROM generate_series(6, 9) id;
      CREATE OR REPLACE FUNCTION pg_temp.stop_detach() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN IF OLD.id = 8 THEN RAISE EXCEPTION 'detach interrupted'; END IF; RETURN OLD; END;
      $$;
      CREATE TRIGGER stop_detach BEFORE DELETE ON #{current}
        FOR EACH ROW EXECUTE FUNCTION pg_temp.stop_detach();
    SQL
    original = keys(table_name)
    expect {
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    }.to raise_error(ActiveRecord::StatementInvalid, /detach interrupted/)
    expect(keys(table_name)).to eq(original)
    connection.execute("DROP TRIGGER stop_detach ON #{current}")
    PartitionGardener.run!(table_name: table_name)
    expect(keys(table_name)).to eq(original)
  ensure
    drop_table_cascade!(current)
  end

  it "refuses to resume a segments checkpoint against a changed catalog" do
    interrupt_at(1)
    connection.execute("DROP TABLE #{current_name(table_name)}")
    original = keys(staging)
    expect {
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    }.to raise_error(PartitionGardener::OrphanedRebalanceStaging)
    expect(keys(staging)).to eq(original)
  end

  it "can retry after the first checkpoint table creation rolls back" do
    checkpoints = unique_table_name("checkpoints")
    config = PartitionGardener.configuration
    config.run_record_table_name = checkpoints
    config.advisory_lock_mode = :transaction
    original = keys(table_name)
    store = config.run_record_store
    interrupt_at(3)
    config.run_record_store = store
    expect(keys(table_name)).to eq(original)
    PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    expect(keys(table_name)).to eq(original)
  ensure
    config.run_record_table_name = PartitionGardener::SqlRunRecordStore::TABLE_NAME
    config.run_record_store = PartitionGardener::MemoryRunRecordStore.new
    drop_table_cascade!(checkpoints)
  end

  [1, 3, 5].each do |id|
    it "restores exactly the original keys after interruption at id #{id}" do
      original = keys(table_name)
      interrupt_at(id)
      expect(PartitionGardener::RunRecord.load(table_name).phase).to eq("segments")
      expect(keys(table_name) + keys(staging)).to eq(original)
      expect(keys(staging).first.first).to eq(id)
      2.times do
        PartitionGardener.run!(table_name: table_name)
        expect(keys(table_name)).to eq(original)
        expect(connection.table_exists?(staging)).to be(false)
        expect(PartitionGardener::RunRecord.load(table_name)).to be_nil
      end
    end
  end

  it "refuses an unmatched checkpoint even with a complete catalog" do
    interrupt_at(1)
    original = keys(staging)
    PartitionGardener::RunRecord.start(table_name: table_name, plan_signature: "different")
    expect {
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    }.to raise_error(PartitionGardener::OrphanedRebalanceStaging)
    expect(keys(staging)).to eq(original)
  end

  it "clears a matching checkpoint if cleanup committed before the interruption" do
    PartitionGardener.run!(table_name: table_name)
    signature = PartitionGardener.plan(table_name: table_name).plan_signature
    PartitionGardener::RunRecord.start(table_name: table_name, plan_signature: signature).advance!("rows")
    PartitionGardener.run!(table_name: table_name)
    expect(PartitionGardener::RunRecord.load(table_name)).to be_nil
  end

  it "does not report success when the segments checkpoint has lost staging" do
    interrupt_at(1)
    connection.execute("ALTER TABLE #{staging} RENAME TO #{staging}_hidden")
    expect {
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    }.to raise_error(PartitionGardener::OrphanedRebalanceStaging)
  ensure
    drop_table_cascade!("#{staging}_hidden")
  end

  it "refuses to discard populated staging after an inconsistent rows checkpoint" do
    interrupt_at(1)
    original = keys(staging)
    PartitionGardener::RunRecord.load(table_name).advance!("rows", staging_row_count: 0)
    expect {
      PartitionGardener.run!(table_name: table_name, continue_on_error: false)
    }.to raise_error(PartitionGardener::OrphanedRebalanceStaging)
    expect(keys(staging)).to eq(original)
  end
end
