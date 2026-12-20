require "json"

module PartitionGardener
  class Executor
    def self.for_config(config, connection: Connection.connection)
      new(
        connection: connection,
        batch_size: config.fetch(:move_batch_size, MOVE_BATCH_SIZE),
        align_child_columns: config.fetch(
          :align_child_columns,
          PartitionGardener.configuration.align_child_columns
        )
      )
    end

    def initialize(
      connection: Connection.connection,
      batch_size: MOVE_BATCH_SIZE,
      align_child_columns: PartitionGardener.configuration.align_child_columns
    )
      @connection = connection
      @batch_size = batch_size
      @align_child_columns = align_child_columns
    end

    def attach_partition(table_name, partition_name, for_values_clause)
      align_child_columns!(table_name, partition_name)
      sql = <<~SQL
        ALTER TABLE #{quoted_table(table_name)} ATTACH PARTITION #{quoted_table(partition_name)}
        FOR VALUES #{for_values_clause}
      SQL
      @connection.execute(sql)
    end

    def attach_default_partition(table_name, partition_name)
      align_child_columns!(table_name, partition_name)
      sql = <<~SQL
        ALTER TABLE #{quoted_table(table_name)} ATTACH PARTITION #{quoted_table(partition_name)} DEFAULT
      SQL
      @connection.execute(sql)
    end

    def detach_partition(table_name, partition_name, concurrently: false)
      concurrently_keyword = concurrently ? "CONCURRENTLY " : ""
      sql = <<~SQL
        ALTER TABLE #{quoted_table(table_name)} DETACH PARTITION #{concurrently_keyword}#{quoted_table(partition_name)}
      SQL
      @connection.execute(sql)
    end

    def drop_table(table_name)
      sql = <<~SQL
        DROP TABLE IF EXISTS #{quoted_table(table_name)}
      SQL
      @connection.execute(sql)
    end

    def create_partition(table_name, partition_name, for_values_clause)
      sql = <<~SQL
        CREATE TABLE IF NOT EXISTS #{quoted_table(partition_name)} PARTITION OF #{quoted_table(table_name)}
        FOR VALUES #{for_values_clause}
      SQL
      @connection.execute(sql)
    end

    def ensure_detached_partition_table!(table_name, partition_name, conflict_key:)
      sql = <<~SQL
        CREATE TABLE IF NOT EXISTS #{quoted_table(partition_name)} (
          LIKE #{quoted_table(table_name)} INCLUDING ALL
        )
      SQL
      @connection.execute(sql)
      align_child_columns!(table_name, partition_name)

      conflict_columns = conflict_key.map { |column| @connection.quote_column_name(column) }.join(", ")
      sql = <<~SQL
        CREATE UNIQUE INDEX IF NOT EXISTS #{@connection.quote_column_name("#{partition_name}_conflict_key_idx")}
        ON #{quoted_table(partition_name)} (#{conflict_columns})
      SQL
      @connection.execute(sql)
    end

    def move_all_rows_between_partitions!(source_partition_name, destination_partition_name, conflict_key, cursor_columns: conflict_key)
      move_rows_between_partitions!(
        source_partition_name: source_partition_name,
        destination_partition_name: destination_partition_name,
        where_condition: nil,
        conflict_key: conflict_key,
        cursor_columns: cursor_columns
      )
    end

    def drain_rows_between_partitions!(source_partition_name, destination_partition_name, where_condition, conflict_key, cursor_columns: conflict_key)
      move_rows_between_partitions!(
        source_partition_name: source_partition_name,
        destination_partition_name: destination_partition_name,
        where_condition: where_condition,
        conflict_key: conflict_key,
        cursor_columns: cursor_columns
      )
    end

    def move_all_rows_to_parent!(table_name, source_partition_name, conflict_key, cursor_columns: conflict_key)
      ensure_parent_conflict_index!(table_name, conflict_key)
      move_rows_with_keyset!(
        source_partition_name: source_partition_name,
        insert_target: quoted_table(table_name),
        where_condition: nil,
        conflict_key: conflict_key,
        cursor_columns: cursor_columns
      )
    end

    def move_rows_to_parent_partition!(
      table_name:,
      source_partition_name:,
      where_condition:,
      destination_partition_name:,
      conflict_key:,
      record_count:,
      cursor_columns: conflict_key
    )
      ensure_parent_conflict_index!(table_name, conflict_key)

      PartitionGardener.configuration.notify(
        "[PartitionGardener] Moving #{record_count} rows from #{source_partition_name} to #{destination_partition_name}",
        context: {
          table_name: table_name,
          source_partition_name: source_partition_name,
          destination_partition_name: destination_partition_name,
          record_count: record_count
        }
      )

      moved_rows = move_rows_with_keyset!(
        source_partition_name: source_partition_name,
        insert_target: quoted_table(table_name),
        where_condition: where_condition,
        conflict_key: conflict_key,
        cursor_columns: cursor_columns
      )

      PartitionGardener.configuration.notify(
        "[PartitionGardener] Moved #{moved_rows} rows from #{source_partition_name} to #{destination_partition_name}",
        context: {
          table_name: table_name,
          source_partition_name: source_partition_name,
          destination_partition_name: destination_partition_name,
          moved_rows: moved_rows
        }
      )
    end

    private

    def align_child_columns!(parent_table, child_table)
      return unless @align_child_columns

      ChildColumnAlign.new(connection: @connection).align!(parent_table, child_table)
    end

    def quoted_table(name)
      @connection.quote_table_name(name)
    end

    def quoted_conflict_key(conflict_key)
      conflict_key.map { |column| @connection.quote_column_name(column) }.join(", ")
    end

    def move_rows_between_partitions!(source_partition_name:, destination_partition_name:, where_condition:, conflict_key:, cursor_columns:)
      move_rows_with_keyset!(
        source_partition_name: source_partition_name,
        insert_target: quoted_table(destination_partition_name),
        where_condition: where_condition,
        conflict_key: conflict_key,
        cursor_columns: cursor_columns
      )
    end

    def move_rows_with_keyset!(source_partition_name:, insert_target:, where_condition:, conflict_key:, cursor_columns:)
      moved_rows = 0
      last_cursor = nil

      loop do
        batch_result = execute_move_batch(
          source_partition_name: source_partition_name,
          insert_target: insert_target,
          where_condition: where_condition,
          conflict_key: conflict_key,
          cursor_columns: cursor_columns,
          last_cursor: last_cursor
        )

        moved_rows += batch_result[:deleted]
        last_cursor = batch_result[:last_cursor]
        if batch_result[:deleted] != batch_result[:batch_size]
          raise UnmovedRowsRemaining.new(
            source_partition_name: source_partition_name,
            batch_size: batch_result[:batch_size],
            last_cursor: last_cursor
          )
        end
        break if batch_result[:batch_size] < @batch_size
      end

      record_rows_moved!(moved_rows)
      moved_rows
    end

    def record_rows_moved!(count)
      PartitionGardener.configuration.current_run_metrics&.add_rows(count)
    end

    def execute_move_batch(source_partition_name:, insert_target:, where_condition:, conflict_key:, cursor_columns:, last_cursor:)
      columns = cursor_columns.map { |column| @connection.quote_column_name(column) }
      order_sql = columns.join(", ")
      descending = columns.map { |column| "#{column} DESC" }.join(", ")
      conflict_key_sql = quoted_conflict_key(conflict_key)
      cursor_columns_sql = order_sql
      target_exists_sql = column_match_sql("target_rows", "(batch_rows.payload)", conflict_key)
      removable_match_sql = column_match_sql("source_rows", "removable_rows", cursor_columns)
      returning_sql = cursor_columns.map { |column| "source_rows.#{@connection.quote_column_name(column)}" }.join(", ")

      where_parts = []
      where_parts << where_condition if where_condition
      keyset_sql = keyset_after_clause(cursor_columns, last_cursor)
      where_parts << keyset_sql if keyset_sql
      where_clause = where_parts.any? ? "WHERE #{where_parts.join(" AND ")}" : ""

      # A parent scan also sees the source leaf. Only a different physical
      # relation can witness a surviving copy of a skipped insert.
      sql = <<~SQL
        WITH batch_rows AS (
          SELECT ROW(original.*)::#{quoted_table(source_partition_name)} AS payload, original.tableoid AS source_table
          FROM #{quoted_table(source_partition_name)} AS original
          #{where_clause}
          ORDER BY #{columns.map { |column| "original.#{column}" }.join(", ")}
          LIMIT #{@batch_size}
          FOR UPDATE
        ),
        inserted_rows AS (
          INSERT INTO #{insert_target}
          SELECT (payload).* FROM batch_rows
          ON CONFLICT (#{conflict_key_sql}) DO NOTHING
          RETURNING #{cursor_columns_sql}
        ),
        duplicates_at_target AS (
          SELECT (payload).*
          FROM batch_rows
          WHERE EXISTS (
            SELECT 1
            FROM #{insert_target} AS target_rows
            WHERE #{target_exists_sql}
              AND target_rows.tableoid <> batch_rows.source_table
          )
        ),
        removable_rows AS (
          SELECT #{cursor_columns_sql} FROM inserted_rows
          UNION
          SELECT #{cursor_columns_sql} FROM duplicates_at_target
        ),
        deleted_rows AS (
          DELETE FROM #{quoted_table(source_partition_name)} AS source_rows
          USING removable_rows
          WHERE #{removable_match_sql}
          RETURNING #{returning_sql}
        )
        SELECT
          (SELECT COUNT(*)::int FROM deleted_rows) AS deleted,
          (SELECT COUNT(*)::int FROM batch_rows) AS batch_size,
          (
            SELECT row_to_json(last_row)
            FROM (
              SELECT #{order_sql}
              FROM (SELECT (payload).* FROM batch_rows) AS selected_rows
              ORDER BY #{descending}
              LIMIT 1
            ) AS last_row
          ) AS last_cursor
      SQL

      row = @connection.execute(sql).first
      deleted = row["deleted"].to_i
      batch_size = row["batch_size"].to_i
      last_cursor_values = parse_last_cursor(row["last_cursor"], cursor_columns)

      {
        deleted: deleted,
        batch_size: batch_size,
        last_cursor: last_cursor_values
      }
    end

    def column_match_sql(left_alias, right_alias, columns)
      columns.map do |column|
        quoted_column = @connection.quote_column_name(column)
        "#{left_alias}.#{quoted_column} = #{right_alias}.#{quoted_column}"
      end.join(" AND ")
    end

    def keyset_after_clause(columns, last_values)
      return nil if last_values.nil?

      column_sql = columns.map { |column| @connection.quote_column_name(column) }.join(", ")
      value_sql = last_values.map { |value| @connection.quote(value) }.join(", ")
      "(#{column_sql}) > (#{value_sql})"
    end

    def parse_last_cursor(last_cursor_json, cursor_columns)
      return nil if last_cursor_json.nil?

      payload = last_cursor_json.is_a?(String) ? JSON.parse(last_cursor_json) : last_cursor_json
      cursor_columns.map { |column| payload[column] || payload[column.to_s] }
    end

    def ensure_parent_conflict_index!(table_name, conflict_key)
      return if Connection.unique_index_covers?(table_name, conflict_key)

      index_name = "#{table_name}_#{conflict_key.join("_")}_maintenance_conflict_idx"
      columns_sql = conflict_key.map { |column| @connection.quote_column_name(column) }.join(", ")
      sql = <<~SQL
        CREATE UNIQUE INDEX IF NOT EXISTS #{@connection.quote_column_name(index_name)}
        ON #{quoted_table(table_name)} (#{columns_sql})
      SQL
      @connection.execute(sql)

      return if Connection.unique_index_covers?(table_name, conflict_key)

      raise MissingConflictIndex,
        "#{table_name} needs a unique index on (#{conflict_key.join(", ")}) including the partition key for row moves"
    rescue => error
      raise if error.is_a?(MissingConflictIndex)

      raise MissingConflictIndex,
        "#{table_name} needs a unique index on (#{conflict_key.join(", ")}) including the partition key for row moves: #{error.message}"
    end
  end
end
