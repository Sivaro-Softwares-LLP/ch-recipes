# ClickHouse Production Recipes

Real-world operational patterns for running ClickHouse in production. Each recipe comes from actual incidents, debugging sessions, and infrastructure work.

## What This Repo Is

A collection of battle-tested patterns for common production scenarios. Not theory — what actually worked when things broke at 2 AM.

## What This Repo Is Not

- A ClickHouse tutorial (read the docs for that)
- Marketing material
- Copy-paste solutions without context

## Recipes

### Ingestion
- [Kafka to ClickHouse](recipes/ingestion/kafka-to-clickhouse.md) — Streaming data from Kafka without backpressure

### Performance
- [Slow Query Debugging](recipes/performance/slow-query-debugging.md) — Finding why your query is slow

### Partitioning
- [Time-Based Partitioning](recipes/partitioning/time-based-partitioning.md) — Getting partition strategy right from the start

### Monitoring
- [Key Metrics](recipes/monitoring/key-metrics.md) — What to actually watch

### SQL
- [System Queries](sql/system-queries.sql) — Queries that save you during incidents

## Assumptions

- You have a running ClickHouse cluster (single node or replicated)
- You're dealing with production-scale data (millions to billions of rows)
- You've read the ClickHouse documentation

## Contributing

Found a pattern that saved you during an incident? Open a PR. Include the "What went wrong" section — that's what makes these recipes useful.

## License

MIT — see LICENSE file

## Built by Sivaro Labs

Maintained by [Sivaro Labs](https://sivarolabs.com/data/clickhouse/) — diagnostics-first ClickHouse, Kubernetes, and cloud infrastructure engineering.
