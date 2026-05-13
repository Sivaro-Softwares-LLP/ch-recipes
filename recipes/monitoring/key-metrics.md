# Key Metrics to Monitor in ClickHouse

## Problem

ClickHouse exposes hundreds of metrics. You don't need all of them. You need the ones that tell you when things are about to go wrong.

## Context

- Running ClickHouse in production
- Need to detect issues before they become incidents
- Using Prometheus + Grafana or similar

## Solution

### The Metrics That Matter

**1. Query latency (p99)**

```sql
SELECT
    toStartOfInterval(query_start_time, INTERVAL 1 MINUTE) AS minute,
    quantileTDigest(0.99)(query_duration_ms) AS p99_ms,
    count() AS queries
FROM system.query_log
WHERE type = 'QueryFinish'
  AND query_start_time > now() - INTERVAL 1 HOUR
GROUP BY minute
ORDER BY minute;
```

Watch for sustained p99 above 5 seconds. Spikes are normal; sustained high latency means something's wrong.

**2. Merge queue depth**

```sql
SELECT
    database,
    table,
    sum(pending_mutations) AS pending,
    sum(zombie_mutations) AS zombies
FROM system.mutations
WHERE is_done = 0
GROUP BY database, table;
```

If pending mutations keep growing, your merges can't keep up. Check disk I/O and merge thread settings.

**3. Active parts per table**

```sql
SELECT
    database,
    table,
    count() AS parts,
    sum(rows) AS rows,
    formatReadableSize(sum(data_compressed_bytes)) AS size
FROM system.parts
WHERE active = 1
GROUP BY database, table
ORDER BY parts DESC
LIMIT 10;
```

More than 100 active parts means merges aren't keeping up. More than 500 is a problem.

**4. Disk space**

```sql
SELECT
    path,
    formatReadableSize(free_space) AS free,
    formatReadableSize(total_space) AS total,
    round(free_space / total_space * 100, 1) AS free_pct
FROM system.disks;
```

Alert when free space drops below 20%. Below 10% and ClickHouse starts rejecting writes.

**5. Insert rejection rate**

```sql
SELECT
    toStartOfInterval(event_time, INTERVAL 1 MINUTE) AS minute,
    sum(ProfileEvents['InsertQuery']) AS inserts,
    sum(ProfileEvents['RejectedInserts']) AS rejected,
    round(rejected / inserts * 100, 2) AS reject_pct
FROM system.query_log
WHERE type = 'QueryFinish'
  AND event_time > now() - INTERVAL 1 HOUR
GROUP BY minute
HAVING inserts > 0;
```

Any sustained rejection above 0% needs investigation.

**6. Memory pressure**

```sql
SELECT
    formatReadableSize(memory_usage) AS used,
    formatReadableSize(max_memory_usage) AS max,
    round(memory_usage / max_memory_usage * 100, 1) AS pct
FROM system.metrics
WHERE metric = 'MemoryTracking';
```

If memory usage is above 80% of max consistently, queries will start to fail or get killed.

### Grafana Dashboard Queries

For a production dashboard, include:

```promql
# Query duration p99
histogram_quantile(0.99, rate ClickHouse_query_duration_ms_bucket[5m]))

# Parts per table
clickhouse_table_parts{database="your_db"}

# Merge queue
clickhouse_background_pool_task{type="Merge"}

# Insert errors
rate(ClickHouse_InsertQuery_exceptions_total[5m])
```

## Trade-offs

**Pros:**
- These metrics catch most production issues early
- Easy to alert on
- Available from system tables or Prometheus

**Cons:**
- Some issues (like slow queries) require query-level analysis
- Metrics don't tell you the root cause — just that something's wrong
- Need context — a metric spike might be expected (e.g., end-of-month reporting)

## Alternatives

**ClickHouse Exporter:** Use the `clickhouse_exporter` for Prometheus to get more detailed metrics.

**Custom metrics:** For specific issues, add custom metrics in your application code.

**Query log analysis:** For deep debugging, analyze `system.query_log` directly.

## What Went Wrong The First Time

We monitored "queries per second" and "bytes ingested" — the typical ops metrics. They looked fine. The cluster was fine. Until it wasn't.

The issue: we had a query that ran once per day, taking 30 seconds. Fine. Then it started taking 5 minutes. Still "fine" in our metrics — same QPS, same throughput. But the query was blocking other queries because of the thread pool limit.

We added p99 latency and it immediately flagged. The 30-second query was now 5 minutes, and it was blocking. Added query-level alerting after that.

Also learned: disk space alerts need to account for background merges. ClickHouse keeps extra space for merges — if you alert at 10% free, you might already be in trouble. We alert at 30% free now, with a critical alert at 15%.

The other thing: we didn't monitor mutations. A bad insert caused a mutation that got stuck, and it blocked all subsequent inserts on that table for 12 hours before we noticed. Now we alert on pending mutations above 10.