# Domain reference: Inventory / warehouse

Based on reading the actual schemas of Microsoft **WideWorldImporters** (Warehouse schema), **Odoo**
(stock module), **ERPNext** (stock ledger) and **Apache OFBiz** (InventoryItem) — research done December 2026.

Conventions: SQL Server + EF Core, PascalCase plural tables, PK `Id` int (bigint where marked),
optional `TenantId` for SaaS, quantities `decimal(18,4)`, unit costs `decimal(18,6)` (higher precision
on purpose), extended amounts `decimal(18,2)`, UTC `datetime2`, `date` for business dates. Enums as
`tinyint` with CHECK. Standard audit/soft-delete/row-version columns are implied.

## Questions that change this model

1. One warehouse or many? Bins/shelves inside a warehouse?
2. Lots/batches, serial numbers, expiry dates (pharma, food)? FEFO picking?
3. Units of measure: buy in boxes, sell in pieces? Fixed or per-product conversions?
4. Valuation: FIFO, weighted average or standard cost? Is stock value needed for accounting?
5. Reservations against sales orders? Negative stock ever allowed?
6. Purchase orders and goods receipts (GRN)? Transfers between warehouses (with in-transit)?
7. Cycle counts / physical stock-taking?

## Modules (one SQL schema each)

`cat` (products, units) · `wh` (warehouses, locations) · `inv` (documents, ledger, balances, lots,
reservations, costing, counts) · `pur` (purchasing) · `sal` (sales).

## Tables

| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `cat.UnitsOfMeasure` | Units | Code nvarchar(10), Name, Category (Count/Weight/Volume/Length) | UQ(Code) |
| `cat.Products` | Item master (temporal table) | TenantId, Sku nvarchar(50), Name, ProductType (Stocked/Consumable/Service), BaseUomId, Tracking (None/Lot/Serial), HasExpiry, ShelfLifeDays, ValuationMethod (FIFO/WeightedAvg/Standard), StandardCost decimal(18,6), AllowNegativeStock | UQ(TenantId, Sku) |
| `cat.ProductUoms` | Per-product unit conversions | ProductId, UomId, FactorToBase decimal(18,6), Barcode nvarchar(50), IsPurchaseDefault, IsSalesDefault | UQ(ProductId, UomId); filtered UQ(Barcode) |
| `wh.Warehouses` | Warehouses | TenantId, Code, Name, TransitLocationId | UQ(TenantId, Code) |
| `wh.Locations` | Location tree incl. **virtual** locations | WarehouseId NULL (virtual), ParentLocationId, Code, FullPath nvarchar(400), LocationType (View/Internal/Supplier/Customer/InventoryLoss/Transit/Production), Zone, Aisle, Rack, Level, Bin (nvarchar(10)), IsPickable, Barcode | UQ(WarehouseId, Code); IX(FullPath) |
| `wh.ReorderRules` | Min/max reorder | ProductId, WarehouseId, MinQty, MaxQty, MultipleQty | UQ(ProductId, WarehouseId) |
| `inv.Lots` | Lots / serials | ProductId, LotNo nvarchar(50), IsSerial, ExpiryDate, ManufacturedDate, SupplierId | UQ(ProductId, LotNo); IX(ExpiryDate) |
| `inv.StockDocuments` | Receipts, deliveries, transfers, adjustments, scrap, returns | TenantId, DocType, DocNo (SEQUENCE), WarehouseId, Status (Draft/Ready/Done/Cancelled), SourceType + SourceId (PO/SO), PartnerId, BusinessDate, PostedAtUtc | UQ(TenantId, DocType, DocNo); IX(Status, BusinessDate) |
| `inv.StockDocumentLines` | **The plan** | StockDocumentId, ProductId, UomId, Qty, QtyBase, FromLocationId, ToLocationId, LotId, SourceLineId, DoneQtyBase, UnitCost | IX(SourceLineId) |
| `inv.StockLedgerEntries` (bigint) | **Immutable ledger, one row per leg** | StockDocumentLineId, MovementGroupId bigint, ProductId, LocationId, CounterLocationId, LotId, QtyBase (signed), UnitCost, Value decimal(18,2), BusinessDate, PostedAtUtc, ReversesEntryId NULL | IX(ProductId, LocationId, BusinessDate) INCLUDE(QtyBase); IX(StockDocumentLineId); DENY UPDATE/DELETE to the app role |
| `inv.StockBalances` | **Derived on-hand snapshot** (internal/transit locations only) | ProductId, LocationId, LotId, OnHandQty, ReservedQty, `AvailableQty AS (OnHandQty - ReservedQty) PERSISTED`, IsSerial, LastLedgerEntryId | UQ(ProductId, LocationId, LotId); CHECK(ReservedQty >= 0); CHECK(IsSerial = 0 OR OnHandQty IN (0, 1)); CHECK(OnHandQty >= 0) unless negative stock is allowed |
| `inv.StockReservations` | Holds for orders | SourceType, SourceLineId, ProductId, LocationId, LotId, Qty, ConsumedQty, Status, ExpiresAtUtc | IX(SourceType, SourceLineId); filtered IX(ProductId, LocationId) WHERE Status = Active |
| `inv.CostLayers` | FIFO layers | ProductId, WarehouseId, InboundEntryId bigint, ReceivedAtUtc, OriginalQty, RemainingQty, UnitCost | Filtered IX(ProductId, WarehouseId, ReceivedAtUtc) WHERE RemainingQty > 0 |
| `inv.CostLayerConsumptions` | Which layer an issue used | CostLayerId, OutboundEntryId bigint, Qty, UnitCost | |
| `inv.ProductCosts` | Weighted average | ProductId, WarehouseId, AvgUnitCost, Qty, TotalValue | UQ(ProductId, WarehouseId) |
| `inv.StockCounts` / `StockCountLines` | Cycle counts | WarehouseId, CountNo, Status, IsBlind, ScopeLocationId, PostedAtUtc, AdjustmentDocumentId / StockCountId, LocationId, ProductId, LotId, SystemQty (snapshot), CountedQty, VarianceQty (computed), ReasonCode | UQ(StockCountId, LocationId, ProductId, LotId) |
| `pur.Suppliers`, `sal.Customers` | Partners | Code, Name, TaxNo | UQ(TenantId, Code) |
| `pur.PurchaseOrders` / `PurchaseOrderLines` | Purchasing | SupplierId, PoNo, OrderDate, ExpectedDate, Status, CurrencyCode, TotalAmount / PurchaseOrderId, ProductId, UomId, OrderedQty, ReceivedQty (cached from receipts), UnitPrice, TaxPercent | UQ(TenantId, PoNo) |
| `sal.SalesOrders` / `SalesOrderLines` | Sales | Same shape as purchasing, plus ReservedQty and ShippedQty caches | |

## ERD

```mermaid
erDiagram
  UnitsOfMeasure ||--o{ Products : base_uom
  Products ||--o{ ProductUoms : converts
  Warehouses ||--o{ Locations : contains
  Locations ||--o{ Locations : parent_of
  Products ||--o{ Lots : tracked_by
  StockDocuments ||--|{ StockDocumentLines : plans
  StockDocumentLines ||--o{ StockLedgerEntries : posts
  Products ||--o{ StockLedgerEntries : moves
  Locations ||--o{ StockLedgerEntries : at
  Products ||--o{ StockBalances : on_hand
  Locations ||--o{ StockBalances : holds
  Products ||--o{ StockReservations : reserved
  StockLedgerEntries ||--o{ CostLayers : creates
  StockCounts ||--|{ StockCountLines : counts
  Suppliers ||--o{ PurchaseOrders : supplies
  PurchaseOrders ||--|{ PurchaseOrderLines : lines
  PurchaseOrderLines ||--o{ StockDocumentLines : received_by
  SalesOrders ||--|{ SalesOrderLines : lines
  SalesOrderLines ||--o{ StockReservations : reserves
```

## Key design decisions

| Decision | Why | Seen in |
|---|---|---|
| Immutable ledger is the source of truth; balances are a derived cache | Audit, reconciliation, history at any date | All four projects |
| Double-entry between locations, including virtual Supplier/Customer/Loss/Transit | Every receipt, sale, adjustment is just a move | Odoo `stock.location` usage + `stock.move` |
| Planned document lines separate from posted ledger rows | Partial picking, backorders | Odoo move / move.line; ERPNext voucher → stock ledger entry |
| Source reference as SourceType/SourceId/SourceLineId on documents | New document types need no schema change | ERPNext `voucher_type/voucher_no` (instead of one nullable FK per source, as in WWI/OFBiz) |
| OnHand, Reserved and computed Available on the balance row | Promise stock without moving it | Odoo quant, OFBiz QOH/ATP, ERPNext Bin |
| Quantities in base units with per-product conversions; QtyBase snapshot on each line | Mixed units without rounding drift | Odoo uom factor; ERPNext UOM Conversion Detail |
| Lots as their own table; balances keyed by lot; expiry on the lot | FEFO picking, recalls | Odoo, ERPNext Batch, OFBiz |
| FIFO cost layers as a table, not a JSON queue | Queryable, auditable valuation | Odoo `remaining_qty/remaining_value` (ERPNext's `stock_queue` JSON is the counter-example) |
| Corrections by reversing entries; no running balance on ledger rows; posting blocked before a closed period | Avoids "repost storms" after back-dated entries | ERPNext `is_cancelled` + `stock_frozen_upto` |
| Temporal master data, SEQUENCE document numbers, an index on every FK | History of item changes; ordered numbers | WideWorldImporters |
| Hot counters split from temporal master rows | History tables don't fill with counter updates | WWI `StockItemHoldings` (non-temporal) next to temporal `StockItems` |

## Concurrency and volume

- **Stock decrement in one statement:** `UPDATE inv.StockBalances SET OnHandQty = OnHandQty - @q
  WHERE ProductId = @p AND LocationId = @l AND LotId = @lot AND OnHandQty - ReservedQty >= @q`
  (EF Core `ExecuteUpdateAsync`). Zero rows = insufficient stock. Insert ledger rows in the same transaction.
- **Lock order:** touch balance rows in a fixed order (ProductId, LocationId, LotId) to avoid deadlocks.
- **First receipt into a new bin:** INSERT guarded by the unique index; on duplicate-key, retry as UPDATE.
  Never allow duplicate balance rows (Odoo creates duplicates and merges them later).
- **Reservations:** increment ReservedQty with the same conditional pattern.
- **Ledger volume:** bigint keys; partition by BusinessDate at large scale (~100M+ rows); a
  nonclustered columnstore index for analytics (WWI uses columnstore on its transactions table).
- **Nightly reconciliation:** SUM(ledger QtyBase) per key must equal `StockBalances.OnHandQty`.

## Pitfalls seen in real projects

- Float quantities (Odoo, ERPNext).
- INT on-hand column next to a decimal ledger; a single BinLocation string; receipts stored only as PO-line counters (WWI).
- Uniqueness enforced only in application code (Odoo lots); duplicate quants needing a merge job (Odoo).
- Running balances and a JSON FIFO queue on ledger rows → mass reposts after back-dated entries (ERPNext).
- Serial numbers as a delimited list in a text column (ERPNext legacy).
- One nullable FK column per source document type (OFBiz, WWI).

## Sources

- https://github.com/microsoft/sql-server-samples/tree/master/samples/databases/wide-world-importers — `wwi-ssdt` Warehouse/Purchasing tables, Sequences
- https://github.com/odoo/odoo — `addons/stock/models`, `addons/uom`, `addons/product_expiry`, `addons/stock_account`
- https://github.com/frappe/erpnext — `erpnext/stock/doctype` (stock_ledger_entry, bin, serial_and_batch_bundle, batch, stock_reservation_entry, warehouse, item), `stock_ledger.py`, `valuation.py`
- https://github.com/apache/ofbiz-applications — `datamodel/entitydef/product-entitymodel.xml`, `order-entitymodel.xml`
