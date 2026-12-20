require "spec_helper"
require_relative "support/database"
require_relative "support/fixtures"

RSpec.describe "pg connection maintenance", :integration do
  include PartitionGardener::Integration::Fixtures

  let(:today) { Date.new(2026, 7, 5) }
  let(:table_name) { unique_table_name("pg_pgconn") }

  before do
    PartitionGardener::Integration::Database.configure_pg_connection!(today: today)
    create_sliding_window_table!(table_name, today: today)
    register_sliding_window!(table_name, today: today, split_row_threshold: 2)
  end

  after do
    PartitionGardener::RunRecord.clear(table_name)
    drop_table_cascade!(table_name)
  end

  it "runs maintenance through PgConnection with transaction advisory locks" do
    PartitionGardener.configuration.advisory_lock_mode = :transaction
    insert_row!(table_name, id: 1, occurred_on: Date.new(2024, 6, 15))

    expect {
      PartitionGardener.run!(table_name: table_name, job_class_name: "Integration")
    }.not_to raise_error

    archive_partition = month_partition_name(table_name, Date.new(2024, 6, 1))
    expect(partition_attached?(table_name, archive_partition)).to be(true)
  end

  it "defaults standalone connections to session advisory locks" do
    expect(PartitionGardener.configuration.advisory_lock_mode).to eq(:session)
  end

  it "rolls back a failed savepoint without aborting the caller" do
    connection = PartitionGardener.configuration.connection
    connection.transaction do
      expect {
        connection.transaction(requires_new: true) { connection.execute("SELECT 1 / 0") }
      }.to raise_error(PG::DivisionByZero)
      expect(connection.execute("SELECT 1 AS one").first["one"]).to eq("1")
    end
  end

  it "keeps archive materialization inside the caller's transaction" do
    date = Date.new(2024, 6, 15)
    insert_row!(table_name, id: 1, occurred_on: date)
    connection = PartitionGardener.configuration.connection
    expect {
      connection.transaction do
        PartitionGardener.run!(table_name: table_name, continue_on_error: false)
        raise "abort caller"
      end
    }.to raise_error(RuntimeError, "abort caller")
    expect(count_rows(default_name(table_name))).to eq(1)
    expect(partition_attached?(table_name, month_partition_name(table_name, date.beginning_of_month))).to be(false)
  end
end
