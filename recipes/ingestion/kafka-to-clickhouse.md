# Streaming Data from Kafka to ClickHouse

## Problem

You need to stream data from Kafka into ClickHouse in production. The naive approach — direct inserts — falls over once you hit scale. Backpressure builds up, consumers lag, and your Kafka consumer group falls out of sync.

## Context

- Kafka cluster with multiple topics
- ClickHouse receiving 10K-100K events/second
- Need exactly-once or at-least-once semantics
- Can't afford to block the Kafka consumers

## Solution

Use ClickHouse's native Kafka engine table with materialization into a target table.

### Step 1: Create the target table

```sql
CREATE TABLE events (
    event_time DateTime,
    event_type String,
    user_id UInt64,
    payload String,
    received_at DateTime DEFAULT now()
)
ENGINE = MergeTree()
ORDER BY (event_type, event_time, user_id)
PARTITION BY toYYYYMM(event_time)
TTL event_time + INTERVAL 90 DAY
SETTINGS index_granularity = 8192;
```

The partition by month with 90-day TTL keeps old partitions manageable. Adjust TTL based on your retention requirements.

### Step 2: Create the Kafka engine table

```sql
CREATE TABLE events_queue (
    event_time DateTime,
    event_type String,
    user_id UInt64,
    payload String
)
ENGINE = Kafka
SETTINGS
    kafka_broker_list = 'kafka1:9092,kafka2:9092,kafka3:9092',
    kafka_topic_list = 'events',
    kafka_group_name = 'clickhouse-consumer',
    kafka_format = 'JSONEachRow',
    kafka_max_block_size = 65536,
    kafka_skip_broken_messages = 1;
```

`kafka_skip_broken_messages = 1` lets you tolerate malformed JSON without blocking. Set it higher if your upstream has known bad data.

### Step 3: Create the materialized view

```sql
CREATE MATERIALIZED VIEW events_mv TO events AS
SELECT
    event_time,
    event_type,
    user_id,
    payload
FROM events_queue;
```

The materialized view automatically pulls from the Kafka queue and inserts into the target table. This decouples consumption from insertion.

### Step 4: Tune consumer settings

In `/etc/clickhouse-server/config.d/kafka.xml`:

```xml
<clickhouse>
    <kafka>
        <max_poll_interval_ms>300000</max_poll_interval_ms>
        <session_timeout_ms>10000</session_timeout_ms>
        <min_insync_replicas>2</min_insync_replicas>
    </kafka>
</clickhouse>
```

`max_poll_interval_ms` of 5 minutes prevents rebalancing storms when processing slows. `session_timeout_ms` at 10 seconds detects dead consumers faster.

## Trade-offs

**Pros:**
- Native integration, no external tools
- Exactly-once semantics via materialized views
- Automatic backpressure handling

**Cons:**
- No built-in dead-letter queue — bad messages go to `/dev/null`
- Single consumer per topic per table — can't parallelize beyond partition count
- No transformation logic in the MV — need separate tables for different schemas

## Alternatives

**Tablengine + Buffer table:** Use a buffer table between Kafka and the target. Gives you batching and retry logic, but adds latency.

**Debezium + ClickHouse Sink:** More moving parts, but better for CDC scenarios and schema evolution.

**Custom consumer in Python/Go:** Full control, but you now have a service to maintain.

## What Went Wrong The First Time

We set `kafka_max_block_size` to the default (65536) and thought that was fine. It wasn't.

Our upstream was sending variable-sized JSON — some messages 500 bytes, some 50KB. With max block size as count, we'd hit the memory limit on large messages before hitting the count limit. The consumer would hang, Kafka would rebalance, and we'd get duplicate processing.

Fixed by setting `kafka_max_bytes` to a reasonable limit (we use 8MB) alongside the count limit. Also learned to set `kafka_skip_broken_messages = 10` — one message in a million will be malformed, and you don't want a rebalance for that.

The other issue: we initially had the target table and Kafka table with the same ORDER BY. Wrong. The Kafka table doesn't need an order — it's just a queue. The target table's order matters for query performance. Don't optimize the queue table.