-- ClickHouse System Queries for Production Debugging
-- Run these against system tables to diagnose issues

-- =============================================================================
-- QUERY PERFORMANCE
-- =============================================================================

-- Find slowest queries in the last hour
SELECT
    query,
    formatReadableDuration(query_duration_ms / 1000) AS duration,
    formatReadableSize(read_bytes) AS read_bytes,
    read_rows,
    formatReadableSize(memory_usage) AS memory
FROM system.query_log
WHERE type = 'QueryFinish'
  AND query_start_time > now() - INTERVAL 1 HOUR
ORDER BY query_duration_ms DESC
LIMIT 20;

-- Query latency distribution
SELECT
    toStartOfInterval(query_start_time, INTERVAL 1 MINUTE) AS minute,
    count() AS queries,
    quantileTDigest(0.5)(query_duration_ms) AS p50_ms,
    quantileTDigest(0.95)(query_duration_ms) AS p95_ms,
    quantileTDigest(0.99)(query_duration_ms) AS p99_ms
FROM system.query_log
WHERE type = 'QueryFinish'
  AND query_start_time > now() - INTERVAL 1 HOUR
GROUP BY minute
ORDER BY minute;

-- Queries reading most data
SELECT
    query,
    read_rows,
    formatReadableSize(read_bytes) AS read_bytes
FROM system.query_log
WHERE type = 'QueryFinish'
  AND query_start_time > now() - INTERVAL 1 HOUR
ORDER BY read_bytes DESC
LIMIT 10;

-- =============================================================================
-- TABLE AND PART METRICS
-- =============================================================================

-- Active parts per table (alert if > 100)
SELECT
    database,
    table,
    count() AS parts,
    sum(rows) AS rows,
    formatReadableSize(sum(data_compressed_bytes)) AS size
FROM system.parts
WHERE active = 1
GROUP BY database, table
ORDER BY parts DESC;

-- Tables with most data
SELECT
    database,
    table,
    formatReadableSize(sum(data_compressed_bytes)) AS compressed,
    formatReadableSize(sum(data_uncompressed_bytes)) AS uncompressed,
    round(sum(data_compressed_bytes) / sum(data_uncompressed_bytes) * 100, 1) AS ratio
FROM system.parts
WHERE active = 1
GROUP BY database, table
ORDER BY compressed DESC
LIMIT 20;

-- Partition-level detail for a specific table
SELECT
    partition,
    count() AS parts,
    min(min_date) AS min_date,
    max(max_date) AS max_date,
    sum(rows) AS rows,
    formatReadableSize(sum(data_compressed_bytes)) AS size
FROM system.parts
WHERE database = 'default' AND table = 'events' AND active = 1
GROUP BY partition
ORDER BY partition DESC;

-- =============================================================================
-- MERGE AND MUTATION STATUS
-- =============================================================================

-- Pending mutations (alert if growing)
SELECT
    database,
    table,
    count() AS pending,
    sum(parts_to_do) AS rows_to_merge
FROM system.mutations
WHERE is_done = 0
GROUP BY database, table;

-- Recent merge operations
SELECT
    database,
    table,
    formatReadableDuration(elapsed) AS elapsed,
    formatReadableSize(bytes_read) AS read,
    formatReadableSize(bytes_written) AS written,
    num_parts AS parts_merged,
    result_rows AS rows_result
FROM system.merges
WHERE finish_time > now() - INTERVAL 1 HOUR
ORDER BY finish_time DESC
LIMIT 20;

-- =============================================================================
-- RESOURCE USAGE
-- =============================================================================

-- Current memory usage
SELECT
    metric,
    formatReadableSize(value) AS value
FROM system.metrics
WHERE metric IN (
    'MemoryTracking',
    'MaxMemoryTracking',
    'MemoryUsageForUser',
    'MemoryTrackingForUser'
);

-- Disk space by volume
SELECT
    name,
    formatReadableSize(free_space) AS free,
    formatReadableSize(total_space) AS total,
    round(free_space / total_space * 100, 1) AS free_pct
FROM system.disks;

-- Insert errors in last hour
SELECT
    toStartOfInterval(event_time, INTERVAL 1 MINUTE) AS minute,
    sum(ProfileEvents['InsertQuery']) AS inserts,
    sum(ProfileEvents['RejectedInserts']) AS rejected
FROM system.query_log
WHERE type = 'QueryFinish'
  AND event_time > now() - INTERVAL 1 HOUR
GROUP BY minute
HAVING rejected > 0;

-- =============================================================================
-- REPLICA HEALTH (for ReplicatedMergeTree)
-- =============================================================================

-- Replica status
SELECT
    database,
    table,
    replica_name,
    is_stale,
    last_queue_update,
    absolute_delay
FROM system.replicas
WHERE database IN ('default', 'your_db');

-- Parts in queue to receive
SELECT
    database,
    table,
    replica_name,
    last_queue_update,
    queue_size,
    inserts_in_queue,
    merges_in_queue
FROM system.replicas
WHERE absolute_delay > 60;

-- =============================================================================
-- INDEX ANALYSIS
-- =============================================================================

-- Skipping indexes on a table
SELECT
    name,
    type,
    expr,
    formatReadableSize(data_compressed_bytes) AS size
FROM system.skipping_indices
WHERE database = 'default' AND table = 'events';

-- Primary key structure
SELECT
    name,
    type
FROM system.columns
WHERE database = 'default' AND table = 'events' AND is_in_primary_key = 1
ORDER BY primary_key_position;

-- =============================================================================
-- CONNECTIONS AND THREADS
-- =============================================================================

-- Active connections
SELECT
    address,
    count() AS connections,
    sum(is_pending) AS pending
FROM system.sessions
WHERE state = 'Running'
GROUP BY address
ORDER BY connections DESC;

-- Query threads
SELECT
    query_thread,
    count() AS threads,
    sum(is_background) AS background
FROM system.query_thread_log
WHERE event_time > now() - INTERVAL 5 MINUTE
GROUP BY query_thread;

-- =============================================================================
-- KAFKA CONSUMER (for Kafka engine tables)
-- =============================================================================

-- Kafka consumer status
SELECT
    database,
    table,
    consumer_name,
    assigned_partitions,
    offset_lag,
    last_exception
FROM system.kafka_consumers
WHERE database = 'default';

-- =============================================================================
-- USAGE EXAMPLES
-- =============================================================================

-- Find queries on a specific table
-- SELECT query FROM system.query_log
-- WHERE type = 'QueryFinish'
--   AND query LIKE '%events%'
--   AND query_start_time > now() - INTERVAL 1 HOUR;

-- Find queries using a specific function (to identify expensive operations)
-- SELECT query FROM system.query_log
-- WHERE type = 'QueryFinish'
--   AND query LIKE '%groupArray%'
--   AND query_start_time > now() - INTERVAL 1 HOUR;

-- Check for queries without date filter (common performance issue)
-- SELECT query FROM system.query_log
-- WHERE type = 'QueryFinish'
--   AND query NOT LIKE '%toDate%'
--   AND query NOT LIKE '%date >=%'
--   AND query_start_time > now() - INTERVAL 1 HOUR;