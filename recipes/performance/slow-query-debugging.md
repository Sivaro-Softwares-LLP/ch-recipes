# Debugging Slow Queries in ClickHouse

## Problem

A query that used to run in seconds now takes minutes. Or a new query is slow from the start. You need to find out why.

## Context

- Query runs against tables with billions of rows
- Query worked before, or works on smaller datasets
- You have EXPLAIN output but don't know how to read it

## Solution

### Step 1: Get the query plan

```sql
EXPLAIN PIPELINE
SELECT ...
FROM ...
WHERE ...
ORDER BY ...
LIMIT 100;
```

Look for these signals:
- **Reading from all partitions** — indicates missing or ineffective WHERE clause on partition key
- **Full sorting** — indicates ORDER BY on non-indexed columns or missing LIMIT optimization
- **Many small parts** — indicates too many small parts causing merge overhead

### Step 2: Check what the query is actually doing

```sql
SELECT
    database,
    table,
    formatReadableQuantity(rows) AS rows,
    formatReadableSize(data_compressed_bytes) AS compressed,
    formatReadableSize(data_uncompressed_bytes) AS uncompressed,
    compression_ratio
FROM system.parts
WHERE active AND database = 'your_db' AND table = 'your_table'
ORDER BY partition DESC, rows DESC
LIMIT 20;
```

This shows you the partition structure. If you have thousands of small parts, that's your problem — ClickHouse has to read and merge them all.

### Step 3: Check query-level metrics

```sql
SELECT
    query,
    read_rows,
    read_bytes,
    formatReadableDuration(query_duration_ms / 1000) AS duration,
    ProfileEvents
FROM system.query_log
WHERE type = 'QueryFinish'
  AND query_start_time > now() - INTERVAL 1 HOUR
ORDER BY query_duration_ms DESC
LIMIT 10;
```

Look for queries with high `read_bytes` relative to `read_rows` — indicates reading too much data.

### Step 4: Check for missing indexes

```sql
SELECT
    name,
    type,
    expr,
    formatReadableSize(data_compressed_bytes) AS size
FROM system.skipping_indices
WHERE database = 'your_db' AND table = 'your_table';
```

If you're filtering on a column but have no skipping index on it, ClickHouse reads every row in the relevant partitions.

### Step 5: Check for suboptimal data types

```sql
SELECT
    name,
    type,
    data_compressed_bytes,
    data_uncompressed_bytes
FROM system.columns
WHERE database = 'your_db' AND table = 'your_table'
ORDER BY data_uncompressed_bytes DESC
LIMIT 10;
```

If you see `String` on columns that could be `Enum` or `LowCardinality(String)`, that's wasted space and slower comparisons.

## Common Fixes

**Add a date filter:** If your WHERE clause doesn't include the partition key, ClickHouse reads all partitions.

```sql
-- Slow
SELECT * FROM events WHERE user_id = 12345;

-- Fast (if partitioned by date)
SELECT * FROM events
WHERE user_id = 12345
  AND event_date >= '2024-01-01';
```

**Use PREWHERE:** ClickHouse's PREWHERE optimization only works if the WHERE clause references columns in the ORDER BY or primary key.

```sql
-- This uses PREWHERE effectively
SELECT user_id, event_type
FROM events
WHERE event_date = '2024-01-15'
  AND event_type = 'purchase';

-- This doesn't — filtering on non-key column first
SELECT user_id, event_type
FROM events
WHERE payload LIKE '%error%'
  AND event_date = '2024-01-15';
```

**Add a skipping index:**

```sql
ALTER TABLE events ADD INDEX idx_type event_type TYPE bloom_filter(0.01) GRANULARITY 4;
```

Bloom filters help with IN and equality checks on string columns.

## Trade-offs

**Pros:**
- System tables give you detailed visibility
- Query log captures everything
- Most fixes don't require schema changes

**Cons:**
- Some fixes require ALTER TABLE — can be expensive on large tables
- Indexes add write overhead
- Debugging takes time — the system is complex

## Alternatives

**ClickHouse Keeper:** For really complex queries, use `EXPLAIN ESTIMATE` to see estimated rows before running.

**clickhouse-benchmark:** Use the built-in analyzer to compare query performance over time.

**Materialized views:** For frequently slow queries, pre-aggregate.

## What Went Wrong The First Time

We had a query that ran in 2 seconds on 100M rows, then took 20 minutes on 500M rows. The EXPLAIN looked identical. Same partitions, same order, same filter order.

The problem: we had 500 partitions, each with ~1M rows. ClickHouse was reading all 500 parts because our WHERE clause on the partition key was too broad. The query was "select everything from the last 90 days" but our partition key was `toYYYYMMDD(event_time)` — so it was reading 90 partitions, each with 1M rows, doing full scans.

The fix: we added a secondary partition key `toYYYYMM(event_time)` and changed the query to filter on month first. Went from 20 minutes to 3 seconds.

The lesson: ClickHouse reads entire partitions. If your partition granularity doesn't match your query patterns, you're reading way more than you need. Also learned to check `system.parts` for part count — if you have more than a few hundred active parts per table, that's a sign something's wrong with your merge policy.