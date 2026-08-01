# Architecture

## Cross-cloud connection

Snowflake account: AWS, `eu-west-2` (London).
Source storage: Azure Data Lake Storage Gen2, hierarchical namespace enabled.

Connected via a **storage integration** rather than a SAS token. Snowflake registers a service
principal in the Entra ID tenant; that principal is granted `Storage Blob Data Contributor` on the
container through Azure RBAC. No key, token or secret exists in source control, and credential
rotation is Azure's responsibility.

`STORAGE_ALLOWED_LOCATIONS` is the security boundary — a developer holding `CREATE STAGE` cannot
point a stage outside the approved path prefixes, because only `ACCOUNTADMIN` can alter the
integration.

Setup order matters and is counter-intuitive: the integration must be created *first*, because the
consent URL it returns is what creates Snowflake's identity in the tenant. Until consent is granted
there is nothing in Azure to assign a role to.

## RBAC model

```
                ACCOUNTADMIN
                 /        \
          SYSADMIN      SECURITYADMIN
              |               |
    FR_PAYMENTS_ENGINEER   USERADMIN
    FR_PAYMENTS_ANALYST
              |
    AR_PAYMENTS_{COMMON,BRONZE,SILVER,GOLD}_RW
    AR_PAYMENTS_GOLD_READ
```

Two layers:

- **Access roles** (`AR_*`) hold privileges on objects. Never granted to a person.
- **Functional roles** (`FR_*`) map to jobs. Access roles are granted to these; these are granted
  to users.

When someone changes team, one grant changes rather than an audit of every object. When a new schema
appears, one access role is touched and everyone inherits correctly.

Separation of duties is deliberate: `USERADMIN` creates roles, `SECURITYADMIN` grants privileges,
`SYSADMIN` owns objects. In a regulated environment those are three different teams.

All custom roles are granted up to `SYSADMIN` so it retains visibility of objects they create.

## Storage model

Snowflake stores data in immutable **micro-partitions** (~50–500 MB, columnar) with per-column
min/max metadata enabling automatic partition pruning. Nothing is updated in place: an `UPDATE`
writes new partitions and dereferences the old ones.

That single fact explains three features:

- **Time Travel** — superseded partitions still exist, so a historical query just reads an older
  partition set. Nothing was backed up.
- **Zero-copy cloning** — a clone copies only the metadata pointing at the same partitions.
  Instant, and free until something changes.
- **`MERGE` cost** — changing one row rewrites its whole partition. 1,000 updated rows scattered
  across 800 partitions rewrites 800; the same rows clustered on 3 partitions rewrites 3. That is
  the actual argument for clustering keys.

The design is the same copy-on-write model as Delta Lake — immutable data files plus a metadata
layer tracking which are current — with the files hidden from the user.

## Constraint enforcement

Snowflake enforces **only `NOT NULL`**. `PRIMARY KEY`, `UNIQUE` and `FOREIGN KEY` are accepted as
metadata and ignored.

They are declared anyway, for documentation, BI tool relationship detection, data catalog lineage
and optimizer hints. Uniqueness and referential integrity are enforced by load logic and verified
by explicit checks after each load.
