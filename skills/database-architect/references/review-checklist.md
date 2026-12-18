# Review checklist (designs and schema changes)

Use in DESIGN (self-review) and REVIEW. Each item maps to a section of `standards.md`.
Severity: **Blocker** = must fix before merge; **Fix** = fix in this change; **Suggestion** = optional.

## Data safety (Blocker)

- [ ] No dropped table or column that still holds data, unless this is the contract step of an
      expand/contract change whose expand step already shipped.
- [ ] No narrowed type or length (`nvarchar(200)` → `nvarchar(100)`, `bigint` → `int`) without a data check.
- [ ] Renames are real renames (`RenameColumn`/`RenameTable`), not EF's drop + add.
- [ ] New NOT NULL columns on tables with rows have a default or a backfill step.
- [ ] No edits to a migration that already ran on a shared environment.
- [ ] Large-table operations (new index, type change, backfill) are batched, online, or scheduled.

## Security and tenancy (Blocker)

- [ ] No credentials or connection strings with passwords in any changed file.
- [ ] No string-built SQL (`FromSqlRaw`/`ExecuteSqlRaw` with concatenation or interpolation into raw text).
- [ ] New tenant-owned tables have the tenant key, the tenant query filter, and tenant-first indexes.
- [ ] New sensitive columns are encrypted or have a documented reason not to be; retention is set.

## Model (Fix)

- [ ] Normalized; any denormalization or snapshot has a written reason.
- [ ] No comma-separated ID lists, repeated column groups, EAV tables or polymorphic FKs.
- [ ] Transaction rows snapshot the values of their moment (price, name, tax).
- [ ] Status changes that matter have a history table.

## Columns and constraints (Fix)

- [ ] Names follow the convention and are spelled correctly.
- [ ] Standard columns present: audit, soft delete, row version where required.
- [ ] Every string has a max length; money is decimal with explicit precision; timestamps are UTC
      `datetime2`/`timestamptz`; no nullable booleans.
- [ ] Every relationship has a FK with an explicit delete behaviour.
- [ ] Business uniqueness enforced by tenant-scoped unique indexes, filtered for soft delete.
- [ ] CHECK constraints for ranges and enum values.

## Performance (Fix)

- [ ] Each new query pattern has a supporting index; composite indexes start with the tenant key.
- [ ] No duplicate or overlapping indexes added.
- [ ] New list endpoints are paginated with a max page size.
- [ ] Fast-growing tables have a retention/archiving rule.

## Documentation (Fix)

- [ ] `docs/db/erd.md` and `docs/db/design.md` updated in the same change.
- [ ] Migration name says what it does.
