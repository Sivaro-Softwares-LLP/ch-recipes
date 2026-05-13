# Time-Based Partitioning Strategy

## Problem

Your ClickHouse table is either merging too often (too many small parts) or not often enough (huge parts that take forever to merge). Queries are slow because ClickHouse reads too many parts or too much data per query.

## Context

- Table with time-series data (events, logs, metrics)
- Data volume: millions to billions of rows
- Queries typically filter by time range
- Need to balance write performance against query performance

## Solution

### Partition by the time unit that matches your query pattern

```sql
CREATE TABLE events (
    event_time DateTime,
    event_type String,
    user_id UInt64,
    payload String
)
ENGINE = MergeTree()
ORDER BY (event_type, event_time, user_id)
PARTITION BY toYYYYMM(event_time)
SETTINGS index_granularity = 8192;
```

**Rule of thumb:**
- Daily queries on recent data → partition by day
- Monthly queries on historical data → partition by month
- Queries span years → partition by year

### Set appropriate merge settings

In `/etc/clickhouse-server/config.d/merge.xml`:

```xml
<clickhouse>
    <merge_tree>
        <max_suspicious_broken_parts>5</max_suspicious_broken_parts>
        <max_merge_in_progress>100</max_merge_in_progress>
        <min_merge_bytes_to_prefetch_part>100000000</min_merge_bytes_to_prefetch_part>
    </merge_tree>
</clickhouse>
```

`max_suspicious_broken_parts` prevents automatic merges on tables with too many small parts — this is a safety guard, but it also stops merges when you need them.

### Use TTL to manage data lifecycle

```sql
ALTER TABLE events MODIFY TTL
    event_time + INTERVAL 90 DAY,
    event_time + INTERVAL 1 MONTH TO VOLUME 'slow',
    event_time + INTERVAL 1 YEAR TO DISK 'archive';
```

This moves data to different volumes/disks based on age. Adjust intervals based on your query patterns.

### Monitor part count

```sql
SELECT
    database,
    table,
    count() AS part_count,
    sum(rows) AS total_rows,
    formatReadableSize(sum(data_compressed_bytes)) AS total_size
FROM system.parts
WHERE active
GROUP BY database, table
HAVING part_count > 100
ORDER BY part_count DESC;
```

If any table has more than 100 active parts, investigate. Either your writes are too small, or your merge settings are wrong.

## Trade-offs

**Pros:**
- Partition pruning makes queries fast
- TTL handles data lifecycle automatically
- Easy to understand and maintain

**Cons:**
- Too many partitions = too many parts to merge
- Too few partitions = wide partitions that are slow to scan
- Changing partition strategy requires table rebuild

**Partition granularity table:**

| Data age | Query frequency | Partition by |
|----------|-----------------|---------------|
| Last 7 days | Every minute | DAY |
| 7-30 days | Every hour | DAY |
| 30-365 days | Daily | WEEK |
| 1+ years | Rarely | MONTH |

## Alternatives

**Custom partition key:** If your queries filter by something other than time (e.g., tenant_id), consider composite partition keys.

```sql
PARTITION BY (tenant_id, toYYYYMM(event_time))
```

**ReplacingMergeTree:** For deduplication scenarios, use ReplacingMergeTree with a version column.

```sql
CREATE TABLE events (
    event_id String,
    event_time DateTime,
    payload String,
    version UInt8 DEFAULT 1
)
ENGINE = ReplacingMergeTree(version)
ORDER BY event_id
PARTITION BY toYYYYMM(event_time);
```

**S3 tiering:** For cold data, use S3 and ClickHouse's tiered storage.

## What Went Wrong The First Time

We partitioned by day because "queries are on recent data." What we didn't realize: we had 3 years of data, and queries on the "recent" 90 days still touched 90 partitions. Each partition had 10M rows. The query was doing 90 * 10M = 900M row scans for what should have been a 50M row query.

Fixed by switching to month partitions for data older than 30 days. Query on last 30 days still hits 30 partitions (fast), query on last year hits 12 partitions (acceptable).

The other issue: we set `index_granularity` to 8192 (default) on a table with 100B rows. The primary key index had 12M entries. Queries that used the primary key were fast, but queries that didn't used the full index scan — and 12M index entries takes time to traverse. Increased to 16384 for that table. Smaller index, faster full scans.

Also learned: don't partition by hour unless you really need to. 24 partitions per day, 720 per month. At 1000 parts per table, ClickHouse starts to struggle with merge planning. We capped at 1000 active parts and let TTL and merge policy handle the rest.