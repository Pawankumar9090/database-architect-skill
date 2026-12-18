/* ============================================================================
   database-architect — SQL Server schema audit (read-only)

   Run on a LOCAL / DEV / STAGING copy only. Never on production.
   Reads catalog views and DMVs only; writes nothing to your database.
   Creates one temp table (#Findings) in tempdb for the duration of the session.

   Requires SQL Server 2017+ or Azure SQL. Checks that need extra permissions
   (VIEW DATABASE STATE, VIEW SERVER STATE, msdb) are skipped with a note.

   Run:  sqlcmd -S <server> -d <database> -E -i sqlserver-audit.sql -W -s "|"
   Output: 1) summary  2) findings (CheckId matches references/analysis-checklist.md)
           3) table inventory
   ============================================================================ */
SET NOCOUNT ON;

/* ---- Parameters: adjust per project -------------------------------------- */
DECLARE @TenantColumn     sysname = N'TenantId';   -- tenant key; N'' skips tenant checks
DECLARE @SoftDeleteColumn sysname = N'IsDeleted';
DECLARE @WideTableColumns int     = 40;
DECLARE @LargeTableRows   bigint  = 1000000;
/* -------------------------------------------------------------------------- */

IF OBJECT_ID('tempdb..#Findings') IS NOT NULL DROP TABLE #Findings;
CREATE TABLE #Findings (
    CheckId    varchar(10)    NOT NULL,
    Severity   varchar(10)    NOT NULL,   -- Critical, High, Medium, Low, Review, Info
    ObjectName nvarchar(400)  NOT NULL,
    Detail     nvarchar(max)  NOT NULL
);

IF OBJECT_ID('tempdb..#T') IS NOT NULL DROP TABLE #T;
SELECT t.object_id,
       s.name AS SchemaName,
       t.name AS TableName,
       QUOTENAME(s.name) + N'.' + QUOTENAME(t.name) AS FullName,
       (SELECT SUM(p.rows) FROM sys.partitions p
         WHERE p.object_id = t.object_id AND p.index_id IN (0, 1)) AS RowCnt,
       (SELECT COUNT(*) FROM sys.columns c WHERE c.object_id = t.object_id) AS ColCnt
INTO #T
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
WHERE t.is_ms_shipped = 0
  AND t.name NOT LIKE N'[_][_]EFMigrationsHistory%'
  AND t.name NOT IN (N'sysdiagrams');

IF OBJECT_ID('tempdb..#C') IS NOT NULL DROP TABLE #C;
SELECT c.object_id, T.FullName, c.column_id, c.name AS ColName,
       TYPE_NAME(c.system_type_id) AS TypeName, c.max_length, c.precision, c.scale,
       c.is_nullable, c.is_identity
INTO #C
FROM sys.columns c
JOIN #T T ON T.object_id = c.object_id;

/* ===== Integrity =========================================================== */

-- INT-01 Table without primary key
INSERT #Findings
SELECT 'INT-01', 'High', T.FullName, N'Table has no primary key.'
FROM #T T
WHERE NOT EXISTS (SELECT 1 FROM sys.indexes i WHERE i.object_id = T.object_id AND i.is_primary_key = 1);

-- INT-02 Reference-looking column without a foreign key
INSERT #Findings
SELECT 'INT-02', 'Review', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Name suggests a reference but no FOREIGN KEY exists. Add the FK, or document it as an external-system id.'
FROM #C C
WHERE (C.ColName COLLATE Latin1_General_CS_AS LIKE N'%Id' OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%[_]id')
  AND C.ColName NOT IN (N'Id', N'id', @TenantColumn)
  AND C.TypeName IN ('int', 'bigint', 'smallint', 'tinyint', 'uniqueidentifier')
  AND NOT EXISTS (SELECT 1 FROM sys.foreign_key_columns fkc
                  WHERE fkc.parent_object_id = C.object_id AND fkc.parent_column_id = C.column_id);

-- INT-03 Disabled or untrusted constraints
INSERT #Findings
SELECT 'INT-03', 'High', T.FullName + N' / ' + QUOTENAME(fk.name),
       N'Foreign key is ' + CASE WHEN fk.is_disabled = 1 THEN N'disabled' ELSE N'not trusted' END
       + N': existing rows were never validated and the optimizer ignores it.'
FROM sys.foreign_keys fk JOIN #T T ON T.object_id = fk.parent_object_id
WHERE fk.is_disabled = 1 OR fk.is_not_trusted = 1;

INSERT #Findings
SELECT 'INT-03', 'High', T.FullName + N' / ' + QUOTENAME(ck.name),
       N'CHECK constraint is ' + CASE WHEN ck.is_disabled = 1 THEN N'disabled' ELSE N'not trusted' END + N'.'
FROM sys.check_constraints ck JOIN #T T ON T.object_id = ck.parent_object_id
WHERE ck.is_disabled = 1 OR ck.is_not_trusted = 1;

-- INT-04 Cascade deletes (review each)
INSERT #Findings
SELECT 'INT-04', 'Review', T.FullName + N' / ' + QUOTENAME(fk.name),
       N'ON DELETE CASCADE from ' + QUOTENAME(OBJECT_SCHEMA_NAME(fk.referenced_object_id)) + N'.'
       + QUOTENAME(OBJECT_NAME(fk.referenced_object_id))
       + N'. Keep only if the child cannot exist without the parent.'
FROM sys.foreign_keys fk JOIN #T T ON T.object_id = fk.parent_object_id
WHERE fk.delete_referential_action = 1;

-- INT-05 Business-key-looking column without a unique index
INSERT #Findings
SELECT 'INT-05', 'Review', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Looks like a business key but is not part of any unique index. Add a tenant-scoped unique index if values must be unique.'
FROM #C C
WHERE C.TypeName IN ('varchar', 'nvarchar', 'char', 'nchar')
  AND (C.ColName IN (N'Email', N'Code', N'Slug', N'Sku', N'UserName', N'Username')
       OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%Code'
       OR C.ColName LIKE N'%InvoiceNo' OR C.ColName LIKE N'%InvoiceNumber'
       OR C.ColName LIKE N'%ReceiptNo' OR C.ColName LIKE N'%OrderNo' OR C.ColName LIKE N'%OrderNumber'
       OR C.ColName LIKE N'%AdmissionNo' OR C.ColName LIKE N'%RegistrationNo' OR C.ColName LIKE N'%EmployeeCode')
  AND NOT EXISTS (SELECT 1 FROM sys.index_columns ic
                  JOIN sys.indexes i ON i.object_id = ic.object_id AND i.index_id = ic.index_id
                  WHERE ic.object_id = C.object_id AND ic.column_id = C.column_id AND i.is_unique = 1);

/* ===== Types =============================================================== */

-- TYP-01 float / real
INSERT #Findings
SELECT 'TYP-01',
       CASE WHEN C.ColName LIKE N'%Amount%' OR C.ColName LIKE N'%Price%' OR C.ColName LIKE N'%Total%'
              OR C.ColName LIKE N'%Fee%' OR C.ColName LIKE N'%Balance%' OR C.ColName LIKE N'%Cost%'
              OR C.ColName LIKE N'%Tax%' OR C.ColName LIKE N'%Discount%' OR C.ColName LIKE N'%Salary%'
              OR C.ColName LIKE N'%Fine%' OR C.ColName LIKE N'%Paid%' OR C.ColName LIKE N'%Due%'
            THEN 'High' ELSE 'Medium' END,
       C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Type ' + C.TypeName + N' is approximate; money and quantities need decimal.'
FROM #C C WHERE C.TypeName IN ('float', 'real');

-- TYP-02 money / smallmoney
INSERT #Findings
SELECT 'TYP-02', 'Medium', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Type ' + C.TypeName + N': use decimal(18,2) (or decimal(19,4) for rates).'
FROM #C C WHERE C.TypeName IN ('money', 'smallmoney');

-- TYP-03 legacy datetime
INSERT #Findings
SELECT 'TYP-03', 'Medium', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Legacy ' + C.TypeName + N': use datetime2(3) in UTC (or date for date-only values).'
FROM #C C WHERE C.TypeName IN ('datetime', 'smalldatetime');

-- TYP-04 unlimited strings on values that are normally short
INSERT #Findings
SELECT 'TYP-04', 'Medium', C.FullName + N'.' + QUOTENAME(C.ColName),
       C.TypeName + N'(max) on a value that is normally short: set an explicit length.'
FROM #C C
WHERE C.TypeName IN ('varchar', 'nvarchar') AND C.max_length = -1
  AND (C.ColName LIKE N'%Name' OR C.ColName LIKE N'%Email%' OR C.ColName LIKE N'%Code'
       OR C.ColName LIKE N'%Phone%' OR C.ColName LIKE N'%Mobile%' OR C.ColName LIKE N'%Title'
       OR C.ColName LIKE N'%Status' OR C.ColName LIKE N'%Type' OR C.ColName LIKE N'%Number'
       OR C.ColName LIKE N'%No' OR C.ColName LIKE N'%Slug' OR C.ColName LIKE N'%Sku'
       OR C.ColName LIKE N'%City' OR C.ColName LIKE N'%State' OR C.ColName LIKE N'%Country'
       OR C.ColName LIKE N'%Pincode' OR C.ColName LIKE N'%ZipCode' OR C.ColName LIKE N'%Gender');

INSERT #Findings
SELECT 'TYP-04', 'Info', N'(database)',
       CAST(COUNT(*) AS nvarchar(20)) + N' column(s) are (n)varchar(max) in total. EF Core maps strings without HasMaxLength to nvarchar(max).'
FROM #C C WHERE C.TypeName IN ('varchar', 'nvarchar') AND C.max_length = -1
HAVING COUNT(*) > 0;

-- TYP-05 nullable bit
INSERT #Findings
SELECT 'TYP-05', 'Low', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Nullable bit: make it NOT NULL with a default.'
FROM #C C WHERE C.TypeName = 'bit' AND C.is_nullable = 1;

-- TYP-06 phone / pin / id numbers stored as numbers
INSERT #Findings
SELECT 'TYP-06', 'Medium', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Stored as ' + C.TypeName + N': leading zeros and "+" are lost. Use varchar(n).'
FROM #C C
WHERE C.TypeName IN ('int', 'bigint', 'decimal', 'numeric', 'float')
  AND (C.ColName LIKE N'%Phone%' OR C.ColName LIKE N'%Mobile%' OR C.ColName LIKE N'%Pincode%'
       OR C.ColName LIKE N'%PinCode%' OR C.ColName LIKE N'%ZipCode%' OR C.ColName LIKE N'%PostalCode%'
       OR C.ColName LIKE N'%Aadhaar%' OR C.ColName LIKE N'%Aadhar%' OR C.ColName LIKE N'%AccountNumber%');

-- TYP-07 dates stored as strings
INSERT #Findings
SELECT 'TYP-07', 'Medium', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Date/time value stored as ' + C.TypeName + N': use date, datetime2 or time.'
FROM #C C
WHERE C.TypeName IN ('varchar', 'nvarchar', 'char', 'nchar')
  AND (C.ColName COLLATE Latin1_General_CS_AS LIKE N'%Date' OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%At'
       OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%Time' OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%[_]date'
       OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%[_]at' OR C.ColName LIKE N'%DOB%');

-- TYP-08 deprecated types
INSERT #Findings
SELECT 'TYP-08', 'Medium', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Deprecated type ' + C.TypeName + N': use nvarchar(max) / varchar(max) / varbinary(max).'
FROM #C C WHERE C.TypeName IN ('text', 'ntext', 'image');

/* ===== Modeling ============================================================ */

-- MOD-01 comma-separated lists
INSERT #Findings
SELECT 'MOD-01', 'High', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'String column named like a list: comma-separated IDs cannot have FKs or indexes. Use a child/join table.'
FROM #C C
WHERE C.TypeName IN ('varchar', 'nvarchar', 'char', 'nchar')
  AND (C.ColName COLLATE Latin1_General_CS_AS LIKE N'%Ids' OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%IdList'
       OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%[_]ids' OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%List');

-- MOD-02 repeated column groups (Phone1, Phone2 ...); AddressLine1/2 excluded
INSERT #Findings
SELECT 'MOD-02', 'Review', MIN(C.FullName) + N' (' + LEFT(C.ColName, LEN(C.ColName) - 1) + N'1..n)',
       CAST(COUNT(*) AS nvarchar(10)) + N' numbered columns with the same prefix: usually a missing child table.'
FROM #C C
WHERE C.ColName LIKE N'%[0-9]' AND C.ColName NOT LIKE N'%[0-9][0-9]'
  AND LEFT(C.ColName, LEN(C.ColName) - 1) NOT IN (N'AddressLine', N'Address', N'address_line', N'Line')
GROUP BY C.object_id, LEFT(C.ColName, LEN(C.ColName) - 1)
HAVING COUNT(*) >= 2;

-- MOD-03 very wide tables
INSERT #Findings
SELECT 'MOD-03', 'Review', T.FullName,
       CAST(T.ColCnt AS nvarchar(10)) + N' columns: check whether it mixes several concerns.'
FROM #T T WHERE T.ColCnt > @WideTableColumns;

-- MOD-04 key/value (EAV) shape
INSERT #Findings
SELECT 'MOD-04', 'Review', T.FullName,
       N'Key/value shape. Fine for settings; risky for business data (no types, no constraints, slow queries).'
FROM #T T
WHERE EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id
              AND C.ColName IN (N'Value', N'AttributeValue', N'PropertyValue', N'FieldValue', N'value'))
  AND EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id
              AND C.ColName IN (N'Key', N'Name', N'AttributeName', N'PropertyName', N'FieldName', N'AttributeId', N'key', N'name'));

-- MOD-05 polymorphic references (XxxType + XxxId without FK)
INSERT #Findings
SELECT 'MOD-05', 'Review', C1.FullName + N'.' + QUOTENAME(C1.ColName) + N' + ' + QUOTENAME(C2.ColName),
       N'Type + Id pair without FK: the database cannot enforce this reference.'
FROM #C C1
JOIN #C C2 ON C2.object_id = C1.object_id
          AND C2.ColName = LEFT(C1.ColName, LEN(C1.ColName) - 4) + N'Id'
WHERE C1.ColName COLLATE Latin1_General_CS_AS LIKE N'%_Type' AND LEN(C1.ColName) > 4
  AND NOT EXISTS (SELECT 1 FROM sys.foreign_key_columns fkc
                  WHERE fkc.parent_object_id = C2.object_id AND fkc.parent_column_id = C2.column_id);

/* ===== Tenancy and security ================================================ */

IF @TenantColumn <> N''
BEGIN
    -- TEN-01 tables without the tenant key (review: lookup/global tables are fine)
    INSERT #Findings
    SELECT 'TEN-01', 'Review', T.FullName,
           N'No ' + QUOTENAME(@TenantColumn) + N' column. Fine for global/lookup tables; Critical if rows belong to one tenant.'
    FROM #T T
    WHERE NOT EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id AND C.ColName = @TenantColumn);

    -- TEN-05 tenant key without a foreign key to the tenant table (one summary line)
    INSERT #Findings
    SELECT 'TEN-05', 'Review', N'(' + CAST(COUNT(*) AS nvarchar(10)) + N' tables)',
           QUOTENAME(@TenantColumn) + N' has no FOREIGN KEY on: ' + STRING_AGG(CAST(C.FullName AS nvarchar(max)), N', ')
           + N'. Add FKs to the tenant table so rows cannot point to a tenant that does not exist.'
    FROM #C C
    WHERE C.ColName = @TenantColumn
      AND NOT EXISTS (SELECT 1 FROM sys.foreign_key_columns fkc
                      WHERE fkc.parent_object_id = C.object_id AND fkc.parent_column_id = C.column_id)
    HAVING COUNT(*) > 0;

    -- TEN-02 unique indexes on tenant tables that ignore the tenant key
    INSERT #Findings
    SELECT 'TEN-02', 'High', T.FullName + N' / ' + QUOTENAME(i.name),
           N'Unique index without ' + QUOTENAME(@TenantColumn) + N': uniqueness is enforced across all tenants.'
    FROM sys.indexes i JOIN #T T ON T.object_id = i.object_id
    WHERE i.is_unique = 1 AND i.is_primary_key = 0
      AND EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id AND C.ColName = @TenantColumn)
      AND NOT EXISTS (SELECT 1 FROM sys.index_columns ic JOIN sys.columns c
                        ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                      WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND c.name = @TenantColumn);

    -- TEN-03 composite indexes on tenant tables not starting with the tenant key
    INSERT #Findings
    SELECT 'TEN-03', 'Review', T.FullName + N' / ' + QUOTENAME(i.name),
           N'Composite index does not start with ' + QUOTENAME(@TenantColumn) + N'.'
    FROM sys.indexes i JOIN #T T ON T.object_id = i.object_id
    WHERE i.index_id > 0 AND i.is_primary_key = 0
      AND EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id AND C.ColName = @TenantColumn)
      AND (SELECT COUNT(*) FROM sys.index_columns ic
           WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal > 0) >= 2
      AND NOT EXISTS (SELECT 1 FROM sys.index_columns ic JOIN sys.columns c
                        ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                      WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id
                        AND ic.key_ordinal = 1 AND c.name = @TenantColumn);
END;

-- SEC-01 current login privileges
IF IS_SRVROLEMEMBER('sysadmin') = 1
    INSERT #Findings VALUES ('SEC-01', CASE WHEN SUSER_SNAME() = N'sa' THEN 'Critical' ELSE 'Review' END,
        N'login ' + SUSER_SNAME(),
        N'This audit runs as sysadmin. Critical if the application uses this login: create a least-privilege app login.');
ELSE IF IS_MEMBER('db_owner') = 1
    INSERT #Findings VALUES ('SEC-01', 'Review', N'login ' + SUSER_SNAME(),
        N'This login is db_owner. The application login should have only read/write/execute rights.');

-- SEC-03 sensitive-looking columns stored as text
INSERT #Findings
SELECT 'SEC-03', 'Review', C.FullName + N'.' + QUOTENAME(C.ColName),
       N'Looks sensitive and is stored as ' + C.TypeName + N': confirm it is hashed or encrypted (never store card numbers).'
FROM #C C
WHERE C.TypeName IN ('varchar', 'nvarchar', 'char', 'nchar')
  AND C.ColName NOT LIKE N'%Hash' AND C.ColName NOT LIKE N'%Hashed%' AND C.ColName NOT LIKE N'%Encrypted%'
  AND (C.ColName LIKE N'%Password%' OR C.ColName LIKE N'%Secret%' OR C.ColName LIKE N'%ApiKey%'
       OR C.ColName LIKE N'%Api[_]Key%' OR C.ColName LIKE N'%PrivateKey%' OR C.ColName LIKE N'%Token'
       OR C.ColName LIKE N'%Aadhaar%' OR C.ColName LIKE N'%Aadhar%' OR C.ColName LIKE N'%CardNumber%'
       OR C.ColName LIKE N'%Cvv%' OR C.ColName LIKE N'%AccountNumber%' OR C.ColName LIKE N'%Iban%'
       OR C.ColName COLLATE Latin1_General_CS_AS LIKE N'%Pan' OR C.ColName LIKE N'%PanNumber%');

-- SEC-05 row-level security / temporal tables (information)
INSERT #Findings
SELECT 'SEC-05', 'Info', N'(database)',
       CAST((SELECT COUNT(*) FROM sys.security_policies) AS nvarchar(10)) + N' row-level security policies; '
       + CAST((SELECT COUNT(*) FROM sys.tables WHERE temporal_type = 2) AS nvarchar(10)) + N' system-versioned (temporal) tables.';

/* ===== Performance ========================================================= */

-- PERF-01 FK without a supporting index (first FK column must lead an index)
INSERT #Findings
SELECT 'PERF-01', 'Medium', T.FullName + N' / ' + QUOTENAME(fk.name),
       N'FK column ' + QUOTENAME(COL_NAME(fkc.parent_object_id, fkc.parent_column_id))
       + N' does not lead any index: joins and parent deletes scan the table.'
FROM sys.foreign_keys fk
JOIN #T T ON T.object_id = fk.parent_object_id
JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id = fk.object_id AND fkc.constraint_column_id = 1
WHERE NOT EXISTS (SELECT 1 FROM sys.index_columns ic
                  WHERE ic.object_id = fkc.parent_object_id AND ic.column_id = fkc.parent_column_id
                    AND ic.key_ordinal = 1);

-- PERF-02 heaps
INSERT #Findings
SELECT 'PERF-02', 'Medium', T.FullName, N'Heap (no clustered index).'
FROM #T T JOIN sys.indexes i ON i.object_id = T.object_id AND i.index_id = 0;

-- PERF-03 duplicate and left-prefix-redundant indexes
IF OBJECT_ID('tempdb..#IK') IS NOT NULL DROP TABLE #IK;
SELECT i.object_id, i.index_id, i.name, i.is_unique, i.is_primary_key, i.has_filter,
       STRING_AGG(CAST(ic.column_id AS varchar(10)) + CASE WHEN ic.is_descending_key = 1 THEN 'd' ELSE '' END, ',')
           WITHIN GROUP (ORDER BY ic.key_ordinal) AS KeyCols
INTO #IK
FROM sys.indexes i
JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal > 0
JOIN #T T ON T.object_id = i.object_id
WHERE i.index_id > 0
GROUP BY i.object_id, i.index_id, i.name, i.is_unique, i.is_primary_key, i.has_filter;

INSERT #Findings
SELECT 'PERF-03', 'Medium', T.FullName + N' / ' + QUOTENAME(a.name),
       N'Same key columns as ' + QUOTENAME(b.name) + N': one of them is redundant.'
FROM #IK a JOIN #IK b ON b.object_id = a.object_id AND b.KeyCols = a.KeyCols AND b.index_id < a.index_id
JOIN #T T ON T.object_id = a.object_id
WHERE a.has_filter = 0 AND b.has_filter = 0;

INSERT #Findings
SELECT 'PERF-03', 'Low', T.FullName + N' / ' + QUOTENAME(a.name),
       N'Key columns are a left prefix of ' + QUOTENAME(b.name) + N': probably redundant.'
FROM #IK a JOIN #IK b ON b.object_id = a.object_id AND b.index_id <> a.index_id
     AND b.KeyCols LIKE a.KeyCols + ',%'
JOIN #T T ON T.object_id = a.object_id
WHERE a.is_unique = 0 AND a.is_primary_key = 0 AND a.has_filter = 0 AND b.has_filter = 0;

-- PERF-04 indexes maintained but never read since the last restart
BEGIN TRY
    INSERT #Findings
    SELECT 'PERF-04', 'Review', T.FullName + N' / ' + QUOTENAME(i.name),
           N'No reads since restart, ' + CAST(us.user_updates AS nvarchar(20)) + N' writes. Confirm over a full business cycle before dropping.'
    FROM sys.dm_db_index_usage_stats us
    JOIN sys.indexes i ON i.object_id = us.object_id AND i.index_id = us.index_id
    JOIN #T T ON T.object_id = i.object_id
    WHERE us.database_id = DB_ID() AND i.index_id > 1 AND i.is_primary_key = 0 AND i.is_unique = 0
      AND us.user_seeks + us.user_scans + us.user_lookups = 0 AND us.user_updates > 0;
END TRY
BEGIN CATCH
    INSERT #Findings VALUES ('PERF-04', 'Info', N'(skipped)', N'Index usage stats need VIEW DATABASE STATE: ' + ERROR_MESSAGE());
END CATCH;

-- PERF-05 engine-suggested missing indexes (top 15)
BEGIN TRY
    INSERT #Findings
    SELECT TOP (15) 'PERF-05', 'Review', d.statement,
           N'Suggested: equality(' + ISNULL(d.equality_columns, N'') + N') inequality(' + ISNULL(d.inequality_columns, N'')
           + N') include(' + ISNULL(d.included_columns, N'') + N'); seeks ' + CAST(s.user_seeks AS nvarchar(20))
           + N', impact ' + CAST(CAST(s.avg_user_impact AS int) AS nvarchar(10)) + N'%. Check against real queries.'
    FROM sys.dm_db_missing_index_details d
    JOIN sys.dm_db_missing_index_groups g ON g.index_handle = d.index_handle
    JOIN sys.dm_db_missing_index_group_stats s ON s.group_handle = g.index_group_handle
    WHERE d.database_id = DB_ID()
    ORDER BY s.user_seeks * s.avg_user_impact DESC;
END TRY
BEGIN CATCH
    INSERT #Findings VALUES ('PERF-05', 'Info', N'(skipped)', N'Missing-index DMVs need VIEW SERVER STATE: ' + ERROR_MESSAGE());
END CATCH;

-- PERF-06 large tables and log-like tables (need retention)
INSERT #Findings
SELECT 'PERF-06', 'Review', T.FullName,
       CAST(T.RowCnt AS nvarchar(20)) + N' rows. '
       + CASE WHEN T.TableName LIKE N'%Log%' OR T.TableName LIKE N'%Audit%' OR T.TableName LIKE N'%History%'
                OR T.TableName LIKE N'%Otp%' OR T.TableName LIKE N'%Notification%' OR T.TableName LIKE N'%Event%'
              THEN N'Log/history-type table: needs a retention or archiving rule.'
              ELSE N'Large table: check indexes, archiving and partitioning plan.' END
FROM #T T
WHERE T.RowCnt >= @LargeTableRows
   OR T.TableName LIKE N'%Log%' OR T.TableName LIKE N'%Audit%' OR T.TableName LIKE N'%Otp%'
   OR T.TableName LIKE N'%Notification%';

-- PERF-07 clustered key on uniqueidentifier
INSERT #Findings
SELECT 'PERF-07', CASE WHEN dc.definition LIKE N'%newid()%' THEN 'Medium' ELSE 'Review' END,
       T.FullName + N'.' + QUOTENAME(c.name),
       CASE WHEN dc.definition LIKE N'%newid()%'
            THEN N'Clustered key defaults to NEWID(): random inserts fragment the table. Use NEWSEQUENTIALID() or sequential client GUIDs.'
            ELSE N'Clustered key is a GUID: confirm values are sequential (EF Core default generator), not random.' END
FROM sys.indexes i
JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal = 1
JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
JOIN #T T ON T.object_id = i.object_id
LEFT JOIN sys.default_constraints dc ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
WHERE i.index_id = 1 AND TYPE_NAME(c.system_type_id) = 'uniqueidentifier';

/* ===== Stability and operations =========================================== */

-- STB-01 identity columns and sequences filling up
INSERT #Findings
SELECT 'STB-01',
       CASE WHEN pct >= 80 THEN 'Critical' WHEN pct >= 50 THEN 'High' ELSE 'Info' END,
       FullName, CAST(CAST(pct AS decimal(5, 1)) AS nvarchar(10)) + N'% of the ' + TypeName + N' range used.'
FROM (
    SELECT T.FullName + N'.' + QUOTENAME(ic.name) AS FullName, TYPE_NAME(ic.system_type_id) AS TypeName,
           CAST(ic.last_value AS float) * 100.0 /
           CASE TYPE_NAME(ic.system_type_id) WHEN 'tinyint' THEN 255.0 WHEN 'smallint' THEN 32767.0
                WHEN 'int' THEN 2147483647.0 WHEN 'bigint' THEN 9223372036854775807.0 ELSE NULL END AS pct
    FROM sys.identity_columns ic JOIN #T T ON T.object_id = ic.object_id
    WHERE ic.last_value IS NOT NULL
) x
WHERE pct >= 50;

INSERT #Findings
SELECT 'STB-01', CASE WHEN pct >= 80 THEN 'Critical' ELSE 'High' END, name,
       CAST(CAST(pct AS decimal(5, 1)) AS nvarchar(10)) + N'% of the sequence range used.'
FROM (
    SELECT QUOTENAME(SCHEMA_NAME(s.schema_id)) + N'.' + QUOTENAME(s.name) AS name,
           CAST(s.current_value AS float) * 100.0 / NULLIF(CAST(s.maximum_value AS float), 0) AS pct
    FROM sys.sequences s
) x
WHERE pct >= 50;

-- STB-02 soft-delete tables with unfiltered unique indexes
INSERT #Findings
SELECT 'STB-02', 'Medium', T.FullName + N' / ' + QUOTENAME(i.name),
       N'Unique index on a soft-delete table has no filter: a deleted row blocks re-creating the same value. Add WHERE '
       + QUOTENAME(@SoftDeleteColumn) + N' = 0.'
FROM sys.indexes i JOIN #T T ON T.object_id = i.object_id
WHERE i.is_unique = 1 AND i.is_primary_key = 0 AND i.has_filter = 0
  AND EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id AND C.ColName = @SoftDeleteColumn);

-- STB-03 contested quantities without a row version
INSERT #Findings
SELECT 'STB-03', 'Review', T.FullName,
       N'Has stock/balance/availability-type columns but no rowversion: confirm concurrent updates are protected.'
FROM #T T
WHERE EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id
              AND C.TypeName IN ('int', 'bigint', 'decimal', 'numeric', 'smallint', 'float')
              AND (C.ColName LIKE N'%Quantity%' OR C.ColName LIKE N'%Qty%' OR C.ColName LIKE N'%Stock%'
                   OR C.ColName LIKE N'%Balance%' OR C.ColName LIKE N'%Available%' OR C.ColName LIKE N'%Seats%'
                   OR C.ColName LIKE N'%Capacity%' OR C.ColName LIKE N'%Remaining%'))
  AND NOT EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id AND C.TypeName = 'timestamp');

-- STB-05 database settings
INSERT #Findings
SELECT 'STB-05', sev, N'(database ' + DB_NAME() + N')', msg
FROM (
    SELECT 'Medium' AS sev, N'AUTO_SHRINK is ON: causes fragmentation and CPU spikes. Turn it off.' AS msg
    FROM sys.databases WHERE database_id = DB_ID() AND is_auto_shrink_on = 1
    UNION ALL SELECT 'Medium', N'AUTO_CLOSE is ON: turn it off.'
    FROM sys.databases WHERE database_id = DB_ID() AND is_auto_close_on = 1
    UNION ALL SELECT 'Medium', N'PAGE_VERIFY is ' + page_verify_option_desc + N': use CHECKSUM.'
    FROM sys.databases WHERE database_id = DB_ID() AND page_verify_option_desc <> 'CHECKSUM'
    UNION ALL SELECT 'Review', N'Recovery model SIMPLE: fine for dev; production needs FULL for point-in-time restore.'
    FROM sys.databases WHERE database_id = DB_ID() AND recovery_model_desc = 'SIMPLE'
    UNION ALL SELECT 'Review', N'READ_COMMITTED_SNAPSHOT is OFF: consider it to reduce reader/writer blocking.'
    FROM sys.databases WHERE database_id = DB_ID() AND is_read_committed_snapshot_on = 0
    UNION ALL SELECT 'Review', N'Query Store is OFF: turn it on to track slow queries and plan regressions.'
    FROM sys.databases WHERE database_id = DB_ID() AND is_query_store_on = 0
) s;

BEGIN TRY
    DECLARE @LastFull datetime, @LastLog datetime, @Recovery nvarchar(60);
    SELECT @Recovery = recovery_model_desc FROM sys.databases WHERE database_id = DB_ID();
    SELECT @LastFull = MAX(CASE WHEN type = 'D' THEN backup_finish_date END),
           @LastLog  = MAX(CASE WHEN type = 'L' THEN backup_finish_date END)
    FROM msdb.dbo.backupset WHERE database_name = DB_NAME();
    IF @LastFull IS NULL OR @LastFull < DATEADD(day, -1, GETDATE())
        INSERT #Findings VALUES ('STB-05', 'Review', N'(database ' + DB_NAME() + N')',
            N'Last full backup: ' + ISNULL(CONVERT(nvarchar(30), @LastFull, 120), N'never')
            + N'. Fine for dev; production needs daily full backups and a tested restore.');
    IF @Recovery = 'FULL' AND (@LastLog IS NULL OR @LastLog < DATEADD(hour, -1, GETDATE()))
        INSERT #Findings VALUES ('STB-05', 'Review', N'(database ' + DB_NAME() + N')',
            N'FULL recovery but last log backup: ' + ISNULL(CONVERT(nvarchar(30), @LastLog, 120), N'never')
            + N'. The log grows until it is backed up.');
END TRY
BEGIN CATCH
    INSERT #Findings VALUES ('STB-05', 'Info', N'(skipped)', N'Backup history needs msdb access: ' + ERROR_MESSAGE());
END CATCH;

-- STB-06 tables without audit columns
INSERT #Findings
SELECT 'STB-06', 'Low', T.FullName, N'No CreatedAt-style audit column.'
FROM #T T
WHERE NOT EXISTS (SELECT 1 FROM #C C WHERE C.object_id = T.object_id
                  AND C.ColName IN (N'CreatedAt', N'CreatedOn', N'CreatedDate', N'CreatedUtc', N'CreatedAtUtc',
                                    N'created_at', N'created_on', N'DateCreated', N'CreateDate'));

/* ===== Naming ============================================================== */

-- NAM-01 mixed naming conventions
DECLARE @Snake int = (SELECT COUNT(*) FROM #T WHERE TableName LIKE N'%[_]%');
DECLARE @Other int = (SELECT COUNT(*) FROM #T WHERE TableName NOT LIKE N'%[_]%');
IF @Snake > 0 AND @Other > 0
    INSERT #Findings
    SELECT 'NAM-01', 'Low', T.FullName,
           N'Naming differs from the majority (' + CAST(@Other AS nvarchar(10)) + N' without underscores, '
           + CAST(@Snake AS nvarchar(10)) + N' with).'
    FROM #T T
    WHERE (@Snake < @Other AND T.TableName LIKE N'%[_]%') OR (@Snake >= @Other AND T.TableName NOT LIKE N'%[_]%');

-- NAM-03 vague or leftover names
INSERT #Findings
SELECT 'NAM-03', 'Low', T.FullName, N'Vague or leftover table name: rename, or drop if unused.'
FROM #T T
WHERE T.TableName IN (N'Data', N'Info', N'Details', N'Master', N'Misc', N'Temp', N'Test', N'Table1', N'Tbl')
   OR T.TableName LIKE N'%[_]old' OR T.TableName LIKE N'%[_]bak' OR T.TableName LIKE N'%Backup%'
   OR T.TableName LIKE N'%[_]copy' OR T.TableName LIKE N'%Copy' OR T.TableName LIKE N'%[_]tmp'
   OR T.TableName LIKE N'tmp[_]%' OR T.TableName LIKE N'%[_]test';

/* ===== Output ============================================================== */

-- 1) Summary
SELECT DB_NAME() AS DatabaseName,
       CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(30)) AS EngineVersion,
       CAST(SERVERPROPERTY('Edition') AS nvarchar(60)) AS Edition,
       (SELECT compatibility_level FROM sys.databases WHERE database_id = DB_ID()) AS CompatLevel,
       (SELECT COUNT(*) FROM #T) AS Tables,
       (SELECT SUM(RowCnt) FROM #T) AS TotalRows,
       (SELECT COUNT(*) FROM #Findings WHERE Severity = 'Critical') AS Critical,
       (SELECT COUNT(*) FROM #Findings WHERE Severity = 'High') AS High,
       (SELECT COUNT(*) FROM #Findings WHERE Severity = 'Medium') AS Medium,
       (SELECT COUNT(*) FROM #Findings WHERE Severity = 'Low') AS Low,
       (SELECT COUNT(*) FROM #Findings WHERE Severity = 'Review') AS Review;

-- 2) Findings
SELECT CheckId, Severity, ObjectName, Detail
FROM #Findings
ORDER BY CASE Severity WHEN 'Critical' THEN 1 WHEN 'High' THEN 2 WHEN 'Medium' THEN 3
                       WHEN 'Low' THEN 4 WHEN 'Review' THEN 5 ELSE 6 END,
         CheckId, ObjectName;

-- 3) Inventory
SELECT T.SchemaName, T.TableName, T.RowCnt AS [Rows], T.ColCnt AS [Columns],
       (SELECT COUNT(*) FROM sys.indexes i WHERE i.object_id = T.object_id AND i.index_id > 0) AS Indexes,
       (SELECT COUNT(*) FROM sys.foreign_keys fk WHERE fk.parent_object_id = T.object_id) AS FksOut,
       (SELECT COUNT(*) FROM sys.foreign_keys fk WHERE fk.referenced_object_id = T.object_id) AS FksIn
FROM #T T
ORDER BY T.SchemaName, T.TableName;
