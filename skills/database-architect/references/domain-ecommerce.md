# Domain reference: E-commerce

Based on reading the actual schema code of Microsoft **eShop**, **nopCommerce**, **Saleor**,
**Medusa v2**, Google's **Online Boutique** and Adobe's **Magento Open Source** (research done December 2026).
Use as a starting point and adapt to the project's discovery answers; don't copy tables it doesn't need.

Conventions: SQL Server + EF Core, PascalCase plural tables, PK `Id` (bigint where marked), money
`decimal(18,2)`, tax rates `decimal(9,4)`, UTC `datetime2`, status columns as `tinyint` enums with a
CHECK (per `standards.md`). Standard columns (audit, soft delete, row version) are implied, not listed.
Unique indexes are filtered `WHERE IsDeleted = 0`.

- **Multi-store:** `StoreId` on Carts, Orders, Invoices, PriceLists, ProductStoreListings, Promotions, Reviews.
- **SaaS (many merchants):** add `TenantId` to every table and make it the first column of every
  unique and secondary index (`UX_Products_TenantId_Slug`).

## Questions that change this model

1. Variants? (sizes/colours with their own price, stock and barcode) → Product + ProductVariant split.
2. Several stores, currencies or customer groups with different prices? → price lists.
3. Several warehouses, or click-and-collect? → stock per (variant, warehouse) + reservations.
4. Partial shipments, partial returns, partial refunds? → quantities per order line + shipment/return lines.
5. Coupons and automatic promotions? Stacking rules? Usage limits per customer?
6. Tax regime (GST CGST/SGST/IGST by state, VAT, US sales tax)? Prices shown with or without tax?
7. Marketplace (many sellers)? → add Sellers, seller payouts and a ledger (`domain-ledger-payments.md`).

## Modules (one SQL schema each)

`core` · `catalog` · `pricing` · `inventory` · `customer` · `sales` · `payment` · `shipping` ·
`promotion` · `tax` · `integration`. Real FKs everywhere inside one database. Reference by ID
without FK only across separate service databases (eShop, Medusa).

## Tables

### core
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `core.Stores` | Storefront / channel | Code varchar(32), Name, DefaultCurrencyCode char(3), DefaultLanguageCode, PricesIncludeTax bit | UQ(Code) |
| `core.Currencies` | Currencies in use | Code char(3) PK, DecimalPlaces tinyint, RateToBase decimal(18,8) | |

### catalog
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `catalog.Brands` | Brands | Name, Slug | UQ(Slug) |
| `catalog.Categories` | Category tree | ParentCategoryId, Name nvarchar(200), Slug, Path varchar(900) (`/1/7/42/`), Depth, SortOrder, IsActive | UQ(Slug); IX(Path) for subtree prefix search |
| `catalog.Products` | What the customer sees | Name nvarchar(250), Slug, Description nvarchar(max), BrandId, TaxClassId, Status (Draft/Active/Archived), IsShippingRequired, RatingAverage decimal(3,2), ReviewCount, MetadataJson | UQ(Slug) |
| `catalog.ProductCategories` | Product ↔ category | ProductId, CategoryId, SortOrder | PK(ProductId, CategoryId); IX(CategoryId) |
| `catalog.ProductOptions` / `ProductOptionValues` | Variant axes (Size, Colour) | ProductId, Name / ProductOptionId, Value | UQ(ProductId, Name); UQ(ProductOptionId, Value) |
| `catalog.ProductVariants` | **The sellable SKU** | ProductId, Sku varchar(64), Barcode varchar(32), Name, WeightGrams, TrackInventory, AllowBackorder | UQ(Sku); filtered UQ(Barcode) |
| `catalog.VariantOptionValues` | Variant ↔ option value | VariantId, ProductOptionValueId | PK(both) |
| `catalog.Attributes`, `AttributeValues`, `ProductAttributeValues` | Filterable specs only (RAM, material) | DataType, IsFilterable; Value nvarchar, NumericValue decimal(18,4) | PK(ProductId, AttributeValueId); IX(AttributeValueId) for facets |
| `catalog.ProductMedia` | Images, videos | ProductId, VariantId NULL, Url, AltText, MediaType, SortOrder | |
| `catalog.ProductTranslations` | Per-language text (same for categories) | ProductId, LanguageCode, Name, Description, Slug | UQ(ProductId, LanguageCode) |
| `catalog.ProductStoreListings` | Visibility per store | ProductId, StoreId, IsPublished, PublishedAt | PK(ProductId, StoreId) |
| `catalog.ProductReviews` | Reviews | ProductId, CustomerId, OrderItemId NULL (verified purchase), Rating tinyint CHECK 1–5, Title, Body, Status | IX(ProductId, Status); UQ(CustomerId, ProductId) |

### pricing
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `pricing.PriceLists` | Base, sale and contract prices | StoreId NULL, CurrencyCode, CustomerGroupId NULL, Type (Base/Sale/Contract), Priority, StartsAt, EndsAt, IsActive | IX(StoreId, CurrencyCode, IsActive) |
| `pricing.VariantPrices` | Price per variant per list (tiered by quantity) | PriceListId, VariantId, Amount, CompareAtAmount NULL (strike-through), MinQuantity default 1 | UQ(PriceListId, VariantId, MinQuantity) |

### inventory
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `inventory.Warehouses` | Stock locations | Code, Name, address, IsPickupPoint | UQ(Code) |
| `inventory.StoreWarehouses` | Which warehouses serve a store | StoreId, WarehouseId, Priority | PK(both) |
| `inventory.StockLevels` | On hand and reserved | VariantId, WarehouseId, OnHand int, Reserved int, `Available AS (OnHand - Reserved) PERSISTED` | UQ(VariantId, WarehouseId); CHECK(OnHand >= 0 AND Reserved >= 0) |
| `inventory.StockReservations` | Holds during checkout / for orders | VariantId, WarehouseId, Quantity, CartId NULL, OrderItemId NULL, ExpiresAt, Status | Filtered IX(ExpiresAt) WHERE Status = 'Active' |
| `inventory.StockMovements` (bigint) | Append-only movement log | VariantId, WarehouseId, QuantityDelta, Reason (Receipt/Sale/Return/Adjust/Transfer), ReferenceType, ReferenceId, OccurredAt | IX(VariantId, WarehouseId, OccurredAt) |

For serious warehousing (lots, bins, valuation) use `domain-inventory-warehouse.md` instead of this module.

### customer
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `customer.Customers` | Shopper profile | IdentityUserId nvarchar(450) NULL (no FK into the Identity DB), Email, FirstName, LastName, Phone, CustomerGroupId, IsGuest | Filtered UQ(IdentityUserId); IX(Email) |
| `customer.CustomerAddresses` | Address book | CustomerId, FullName, Line1, Line2, City, Region, PostalCode, CountryCode char(2), Phone, IsDefaultShipping, IsDefaultBilling | IX(CustomerId) |

### sales
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `sales.Carts` | Cart | Id uniqueidentifier (also the browser token), StoreId, CustomerId NULL, CurrencyCode, Status, CouponCode, LastActivityAt, ExpiresAt | IX(LastActivityAt) |
| `sales.CartItems` | Cart lines | CartId, VariantId, Quantity, UnitPriceAtAdd | UQ(CartId, VariantId) |
| `sales.Orders` (bigint) | Order header | OrderNumber varchar(20), PublicId uniqueidentifier, StoreId, CustomerId NULL, CartId, Email, Status, PaymentStatus, FulfillmentStatus, CurrencyCode, ExchangeRateToBase, PricesIncludeTax, Subtotal, DiscountTotal, ShippingTotal, TaxTotal, GrandTotal, AmountPaid, AmountRefunded, Billing*/Shipping* address snapshot (EF owned types), ShippingMethodName, PlacedAt | UQ(OrderNumber); UQ(PublicId); UQ(CartId) (stops double submit); IX(CustomerId, PlacedAt); IX(StoreId, Status, PlacedAt) |
| `sales.OrderItems` (bigint) | Order lines, **snapshot** | OrderId, VariantId NULL (FK, no cascade), Sku, ProductName, VariantName, OptionsJson, ImageUrl, TaxClassCode, Quantity, UnitPrice, DiscountAmount, TaxRate, TaxAmount, LineTotal, QuantityFulfilled, QuantityReturned, QuantityCancelled | IX(OrderId) |
| `sales.OrderStatusHistory` (bigint) | Event log | OrderId, EventType, FromStatus, ToStatus, Note, IsCustomerVisible, ActorType, ActorId, DataJson, OccurredAt | IX(OrderId, OccurredAt) |
| `sales.OrderAdjustments` | Discounts, fees, gift cards applied | OrderId, OrderItemId NULL, Type, PromotionId, CouponCode, Description, Amount | IX(OrderId) |
| `sales.OrderTaxLines` | Tax breakdown | OrderId, OrderItemId NULL, TaxName (CGST/SGST/IGST/VAT), Rate, TaxableAmount, TaxAmount | IX(OrderId) |
| `sales.Invoices`, `sales.CreditNotes` | Legal documents, never edited | Number, OrderId, IssuedAt, totals | UQ(StoreId, FiscalYear, Number) |
| `sales.Returns` / `ReturnItems` | Returns per line quantity | ReturnNumber, OrderId, Status / ReturnId, OrderItemId, Quantity CHECK > 0, ReasonCode, Condition, RestockWarehouseId | UQ(ReturnNumber) |

### payment
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `payment.Payments` | One per gateway payment intent | OrderId, Provider, ProviderPaymentId varchar(255), Method (Card/UPI/Wallet/COD), Amount, AmountAuthorized, AmountCaptured, AmountRefunded, Status, CardBrand, CardLast4 | UQ(Provider, ProviderPaymentId) |
| `payment.PaymentTransactions` (bigint) | Append-only gateway events | PaymentId, ParentTransactionId, Type (Authorize/Capture/Void/Refund/Chargeback), Amount, Status, ProviderTransactionId, IdempotencyKey, RawResponseJson | UQ(PaymentId, IdempotencyKey) |
| `payment.Refunds` | Refunds | PaymentId, OrderId, ReturnId NULL, Amount, Reason, Status, IdempotencyKey | UQ(IdempotencyKey) |
| `payment.WebhookInbox` | Deduplicate gateway webhooks | Provider, ProviderEventId, PayloadJson, ReceivedAt, ProcessedAt | UQ(Provider, ProviderEventId) |
| `payment.SavedPaymentMethods` | Tokens only | CustomerId, Provider, ProviderToken, Brand, Last4, ExpMonth, ExpYear | **Never** card number or CVV |

### shipping, promotion, tax, integration
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `shipping.ShippingMethods` | Rates | StoreId, Name, RateType, Amount, MinSubtotal, MaxWeightGrams | |
| `shipping.Shipments` / `ShipmentItems` | Partial shipments | OrderId, WarehouseId, Carrier, TrackingNumber, Status, ShippedAt, DeliveredAt / ShipmentId, OrderItemId, Quantity | IX(TrackingNumber); UQ(ShipmentId, OrderItemId) |
| `promotion.Promotions` | Rules | Kind (Percent/Amount/FreeShipping/BuyXGetY), Scope, Value, MaxDiscount, MinSubtotal, IsAutomatic, IsStackable, Priority, StartsAt, EndsAt, UsageLimit, UsageLimitPerCustomer, UsedCount, StoreId | |
| `promotion.PromotionTargets` | What a rule applies to | PromotionId + exactly one of ProductId/VariantId/CategoryId/BrandId (real FKs) | CHECK exactly one set |
| `promotion.Coupons` | Many codes per promotion | PromotionId, Code varchar(50), UsageLimit, UsedCount, IsActive | UQ(Code) |
| `promotion.Redemptions` | Usage log | PromotionId, CouponId, OrderId, CustomerId, Amount | IX(PromotionId, CustomerId) |
| `tax.TaxClasses` / `TaxRates` | Tax (HSN groups in India) | Code, Name / TaxClassId, CountryCode, RegionCode NULL, Name, Rate, StartsAt, EndsAt | IX(CountryCode, RegionCode, TaxClassId) |
| `integration.OutboxMessages` | Reliable events | Id uniqueidentifier, Type, PayloadJson, OccurredAt, ProcessedAt, Attempts, LastError | Filtered IX WHERE ProcessedAt IS NULL |
| `integration.IdempotencyKeys` | Safe retries of API calls | Key varchar(100) PK, Operation, RequestHash binary(32), ResponseJson, ExpiresAt | |

## ERD (core)

```mermaid
erDiagram
  Stores ||--o{ Orders : sells
  Stores ||--o{ PriceLists : uses
  Categories ||--o{ Categories : parent
  Categories ||--o{ ProductCategories : groups
  Products ||--o{ ProductCategories : in
  Products ||--|{ ProductVariants : has
  PriceLists ||--o{ VariantPrices : contains
  ProductVariants ||--o{ VariantPrices : priced
  Warehouses ||--o{ StockLevels : holds
  ProductVariants ||--o{ StockLevels : stocked
  ProductVariants ||--o{ StockReservations : held
  Customers ||--o{ CustomerAddresses : has
  Customers ||--o{ Carts : owns
  Carts ||--|{ CartItems : contains
  Customers ||--o{ Orders : places
  Orders ||--|{ OrderItems : contains
  OrderItems }o--o| ProductVariants : snapshot_of
  Orders ||--o{ OrderStatusHistory : logs
  Orders ||--o{ Payments : paid_by
  Payments ||--o{ PaymentTransactions : records
  Orders ||--o{ Shipments : shipped_in
  Shipments ||--|{ ShipmentItems : contains
  Orders ||--o{ Returns : has
  Returns ||--|{ ReturnItems : contains
  Promotions ||--o{ Coupons : issues
```

## Key design decisions

| # | Decision | Why | Who does it |
|---|---|---|---|
| 1 | Product ≠ Variant (SKU); option tables for variant axes | Price, stock and barcode belong to what you actually sell | Saleor, Medusa (nopCommerce's XML combinations are the counter-example) |
| 2 | Core fields as columns; typed attributes only for filterable specs; extras in a JSON column | Avoids EAV cost and indexer complexity | Saleor (typed attributes + JSONB metadata); Magento EAV is the counter-example |
| 3 | Prices outside the product, in price lists by store, currency, customer group, quantity | Multi-currency, B2B and sales without editing products | Saleor channel listings, Medusa PriceSet, nopCommerce PriceList/TierPrice |
| 4 | Stock per (variant, warehouse) with OnHand + Reserved, expiring reservations, movement log | No overselling; full audit trail | Saleor Stock/Reservation/Allocation, Medusa InventoryLevel, nopCommerce |
| 5 | Order lines and addresses are snapshots; line → variant FK is nullable | Catalog edits/deletes never rewrite history | eShop, Saleor, Medusa |
| 6 | Totals, tax and discount breakdown, currency and rate stored on the order | Invoices and reports need fixed numbers | nopCommerce, Magento, Saleor |
| 7 | Public order number and PublicId separate from the PK; guest cart IDs not guessable | No enumeration of orders/carts | Saleor `number`, nopCommerce `OrderGuid`, Magento `quote_id_mask` |
| 8 | Separate Status, PaymentStatus, FulfillmentStatus + history table | Each process changes on its own | Saleor, eShop |
| 9 | One payment per gateway intent; append-only transactions with idempotency key; tokens only | Partial captures, multiple refunds, PCI | Saleor TransactionItem/Event, Magento, eShop's card-data removal migration |
| 10 | Fulfilment and returns per line quantity | Partial shipments and returns | nopCommerce ShipmentItem, Saleor FulfillmentLine, Medusa |
| 11 | Promotion rule + many coupon codes + redemption log; applied discount copied onto the order | Limits and history | Saleor, nopCommerce, Medusa |
| 12 | Outbox and idempotency tables written in the same transaction | Reliable events, safe retries | eShop `IntegrationEventLog`, `requests` |
| 13 | One translation table per entity with real FKs | No polymorphic EntityName tables | Saleor (nopCommerce `LocalizedProperty` is the counter-example) |

## Concurrency and volume

- **Reserve stock in one statement:** `UPDATE inventory.StockLevels SET Reserved = Reserved + @q
  WHERE VariantId = @v AND WarehouseId = @w AND OnHand - Reserved >= @q`; 0 rows = out of stock.
  EF Core: `ExecuteUpdateAsync`. A sweeper job releases expired reservations.
- **Double-submit:** UQ(CartId) on Orders + idempotency key on the checkout call.
- **Fastest-growing tables:** Carts/CartItems (most carts never convert: purge guest carts after ~30
  days or keep anonymous carts in Redis with a TTL), StockMovements, PaymentTransactions,
  OrderStatusHistory, WebhookInbox, OutboxMessages, IdempotencyKeys (bigint keys; purge outbox,
  idempotency and webhook rows after 7–30 days; partition ledgers by month at large volume).
- **Admin lists and reports:** a denormalized order grid table and daily aggregates (Magento's
  `sales_order_grid`, `*_aggregated_daily`), not queries on live order tables.
- **Catalog search:** a search engine (Elasticsearch, Azure AI Search) fed by the outbox.

## Pitfalls seen in real projects

- God tables: nopCommerce `Product` (~110 columns), Magento `sales_order` (~60 money columns).
- Structure hidden in strings: XML/CSV such as `AttributesXml`, `RequiredProductIds` (nopCommerce).
- Polymorphic EntityId/EntityName tables without FKs (nopCommerce `StoreMapping`, `LocalizedProperty`).
- EAV for everything, then index/flat tables and reindex jobs to make it fast (Magento; Adobe now
  discourages its own flat catalog).
- Card numbers and CVV in the database (nopCommerce `CardNumber`, `CardCvv2`).
- One transaction-ID column on the order header: breaks partial captures and multiple refunds (nopCommerce).
- Single stock column with no reservation: overselling (eShop demo).
- SQL built by string interpolation (Online Boutique `AlloyDBCartStore`).
- No FKs inside one database because of "module isolation" (Medusa design copied into a monolith).
- Product names limited to 50 characters (eShop).

## Sources

- https://github.com/dotnet/eShop — Catalog.API, Ordering.Domain/Infrastructure, IntegrationEventLogEF, Basket.API
- https://github.com/nopSolutions/nopCommerce — Nop.Core/Domain, Nop.Data migrations
- https://github.com/saleor/saleor — product, channel, warehouse, checkout, order, payment, discount, tax models
- https://github.com/medusajs/medusa — modules/pricing, inventory, product, cart, order, payment, promotion; https://docs.medusajs.com/learn/fundamentals/module-links
- https://github.com/GoogleCloudPlatform/microservices-demo — cartservice stores, productcatalogservice
- https://github.com/magento/magento2 — Catalog, Sales, CatalogInventory, Quote `db_schema.xml`
- https://experienceleague.adobe.com/en/docs/commerce-admin/catalog/catalog/catalog-flat
