# Payments Analytics Platform on Snowflake

End-to-end lakehouse pipeline for card transaction data: **ADLS Gen2 → Snowflake → star schema**,
built with Medallion architecture, SCD Type 2 history, RBAC governance and full data lineage.

Cross-cloud by design: the Snowflake account runs on **AWS (eu-west-2)** while source data lands in
**Azure Data Lake Storage Gen2**, connected through a credential-free storage integration.

---

## Architecture

```
  ADLS Gen2                Snowflake
  ┌──────────┐    ┌──────────────────────────────────────────────┐
  │ landing/ │    │  BRONZE          SILVER            GOLD      │
  │  _raw/   │───▶│  raw_          ┌ transactions ┐  ┌ dim_date  │
  │  *.csv   │    │  transactions  │ customers    │  │ dim_customer (SCD2)
  └──────────┘    │  + rejects     │ accounts     │─▶│ dim_account
        │         │                │ cards        │  │ dim_card
        │         │  untyped       │ merchants    │  │ dim_merchant
        │         │  append-only   └ branches ────┘  │ dim_branch
        │         │                                  └ fct_transactions
        │         └──────────────────────────────────────────────┘
        │              ▲
        └──────────────┘
      external stage +
    storage integration
     (Entra ID, no secrets)
```

| Layer  | Grain | Purpose |
|--------|-------|---------|
| Bronze | one row per transaction per file | Raw landing. All VARCHAR. Append-only. Lineage captured. |
| Silver | one row per entity | Cleansed, typed, deduplicated. Current truth. |
| Gold   | one row per entity *version* | Star schema. Surrogate keys, SCD Type 2 history. |

---

## Stack

Snowflake (Enterprise) · Azure Data Lake Storage Gen2 · SQL · Snowpark (Python) · dbt · GitHub Actions

**Snowflake features used:** external stages, storage integration, `COPY INTO` with `VALIDATE`
reject capture, sequences, `MERGE`, Streams & Tasks, stored procedures, Time Travel,
zero-copy cloning, RBAC role hierarchy, dynamic data masking, row access policies.

---

## Run order

```
sql/01_setup_account_objects.sql      warehouse, database, schemas
sql/02_roles_and_grants.sql           RBAC: access roles + functional roles
sql/03_file_format_and_azure_stage.sql file format, storage integration, external stage
sql/04_bronze_table_and_load.sql      Bronze table, reject quarantine, COPY
sql/05_bronze_profiling.sql           data profiling (read-only)
sql/06_silver_tables.sql              Silver DDL, six entity tables
sql/07_silver_load.sql                Silver transformation
sql/08_gold_dim_date.sql              generated date dimension
sql/09_gold_dim_customer_scd2.sql     SCD Type 2 dimension, two-pass MERGE
sql/10_gold_dims_type1.sql            four Type 1 dimensions
sql/11_gold_fact.sql                  fact table, surrogate key resolution
sql/99_teardown.sql                   drop everything
```

Replace `<YOUR_TENANT_ID>`, `<STORAGE_ACCOUNT>` and `<YOUR_USERNAME>` before running.

---

## Design decisions

**Bronze is entirely VARCHAR.** If `AMOUNT` were `NUMBER` and one row contained `"N/A"`, that row
is rejected and the evidence of what the source actually sent is lost. Casting happens in Silver,
where failures can be quarantined *and* inspected.

**Nulls in fact foreign keys are modelled, not cleaned.** 1,857 transactions have no merchant —
because withdrawals, deposits and transfers genuinely have none (760 + 760 + 337 = 1,857 exactly).
Each dimension carries an unknown member (`SK = -1`, labelled *Not Applicable*), so every fact row
joins successfully and `COUNT(*)` stays truthful. An inner join would silently delete those rows.

**Only the customer dimension is SCD Type 2.** Customer change is business-meaningful: a move from
Retail to Premium must leave March's revenue attributed to Retail. A merchant fixing a typo needs no
history. Modelling every dimension as Type 2 is a common mistake.

**Type 2 uses a two-pass MERGE.** One change requires two actions — close the old row *and* open a
new one — but `MERGE` fires one action per matched row. A changed customer *matches*, so the
`NOT MATCHED` branch is unreachable. Pass 1 closes; pass 2 anti-joins to insert. Both run inside one
transaction so a failure cannot leave a customer with no current row.

**Change detection uses a hash, not column comparison.** `ATTRIBUTE_HASH` is `MD5` over an
`ARRAY_CONSTRUCT` of the descriptive attributes. One comparison replaces six `IS DISTINCT FROM`
tests, is NULL-safe, and does not need editing when a column is added.

**DECIMAL for money, never FLOAT.** Binary floating point cannot represent `0.10` exactly and sums
drift — unacceptable in payments.

**RBAC separates access roles from functional roles.** Access roles (`AR_*`) hold privileges on
objects; functional roles (`FR_*`) map to jobs and are what users receive. `FUTURE` grants mean
tables created later inherit permissions automatically — without them, RBAC rots as the schema grows.

---

## Data quality

- **Structural rejects** captured at load via `VALIDATE(table, JOB_ID => '_last')` into a quarantine
  table retaining the original delimited line.
- **Business-rule validation** in Silver using `TRY_TO_*` casts, which yield NULL instead of aborting
  so bad values can be counted rather than stopping at the first one.
- **Control-total reconciliation** between layers: row counts and amount sums must match.
- **Lineage** on every Bronze row: source filename, physical line number, file last-modified
  timestamp, file content hash, load timestamp and loading role.

## Source data

5,000 synthetic Indian card transactions — customers, accounts, cards, merchants (with MCC codes),
branches, four channels (POS / ATM / Online / Mobile), five transaction types, approved and declined.
