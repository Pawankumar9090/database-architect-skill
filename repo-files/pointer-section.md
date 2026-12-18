<!-- database-architect:start -->
## Database work

This repo uses the `database-architect` skill at `{{SKILL_PATH}}/`. For any database task, read
`{{SKILL_PATH}}/SKILL.md` first and follow it:

- New database, new module or several related tables: **DESIGN** mode (discovery questions first).
- Analyze, audit or improve the existing database: **ANALYZE** mode.
- Before committing a migration or schema change: **REVIEW** mode.
- "What database structure should a <type> project use?": **REFERENCE** mode.

Project-specific rules are in `docs/db/PROJECT_DB_RULES.md` and override the skill's standards.

- Never run migrations or `dotnet ef database update` against a shared or production database.
- Never put connection strings or passwords in committed files.
- Update `docs/db/erd.md` and `docs/db/design.md` in the same change as the schema.
<!-- database-architect:end -->
