# Domain reference: Hotel / booking (PMS)

Based on reading the actual schemas of **QloApps** (hotel booking on PrestaShop), **OCA PMS** (Odoo
Community Association property management), and **Apache OFBiz** accommodation/fixed-asset entities —
research done December 2026. Also fits rentals, appointments and any "capacity per date" booking.

Conventions: SQL Server + EF Core, PascalCase plural tables, PK `Id` int (bigint where marked), optional
`TenantId` on every table for SaaS, money `decimal(18,2)`, rates `decimal(9,4)`, stay dates as `date`
using half-open ranges `[Arrival, Departure)`, UTC `datetime2` for instants. Enums stored as `tinyint`
with CHECK. Standard audit/soft-delete/row-version columns are implied.

## Questions that change this model

1. One property or many (chains)? One time zone or several?
2. Sell by room type (assign a room later) or by specific room?
3. Channel manager / OTAs (Booking.com, Expedia, MakeMyTrip)? Two-way sync of rates and availability?
4. Rate plans: seasonal prices, derived plans (e.g. "breakfast = base + 500"), min/max stay, closed to arrival?
5. Overbooking allowed? Cart holds while a guest pays?
6. Cancellation and no-show penalties? Deposits / guarantees?
7. Folio: room-only, or restaurant, laundry and other charges posted to the room? Split bills?

## Modules (one SQL schema each)

`prop` (property, rooms) · `rate` (rate plans, calendar, inventory, policies) · `res` (guests,
reservations) · `fin` (folios, charges, taxes, payments) · `ops` (housekeeping) · `chn` (channel manager).

## Tables

| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `prop.Properties` | A hotel | TenantId, Code nvarchar(20), Name nvarchar(200), TimeZoneId varchar(64), CurrencyCode char(3), CheckInTime time, CheckOutTime time | UQ(TenantId, Code) |
| `prop.RoomTypes` | What is sold | PropertyId, Code, Name, BaseOccupancy, MaxAdults, MaxChildren, MaxOccupancy (tinyint) | UQ(PropertyId, Code) |
| `prop.Rooms` | Physical rooms | PropertyId, RoomTypeId, RoomNumber nvarchar(20), Floor nvarchar(10), HousekeepingStatus (Clean/Dirty/Inspected), IsActive | UQ(PropertyId, RoomNumber) |
| `prop.RoomBlocks` | Out of order / out of service | RoomId, FromDate, ToDate (exclusive), BlockType, Reason | IX(RoomId, FromDate); CHECK(ToDate > FromDate) |
| `rate.CancellationPolicies` | Penalty rules | PropertyId, Name, FreeUntilDaysBefore smallint, LatePenaltyType (Percent/Nights/Amount), LatePenaltyValue decimal(18,2), NoShowPenaltyType, NoShowPenaltyValue decimal(18,2) | |
| `rate.RatePlans` | Rate plans | PropertyId, Code, Name, MealPlan, CancellationPolicyId, ParentRatePlanId NULL (derived), AdjustType, AdjustValue decimal(18,2), PricesIncludeTax | UQ(PropertyId, Code) |
| `rate.RateCalendarDays` | Price + restrictions per stay date | RatePlanId, RoomTypeId, StayDate, Price, ExtraAdult, ExtraChild (decimal(18,2)), MinLos, MaxLos smallint, ClosedToArrival, ClosedToDeparture, StopSell bit | UQ(RatePlanId, RoomTypeId, StayDate) |
| `rate.RoomTypeInventories` | **The row that gets locked** | PropertyId, RoomTypeId, StayDate, PhysicalRooms, OutOfOrder, Sold, Held, OverbookLimit (smallint) | UQ(RoomTypeId, StayDate); IX(PropertyId, StayDate) INCLUDE counters; CHECK(Sold + Held + OutOfOrder <= PhysicalRooms + OverbookLimit) |
| `res.Guests` | Guest profile | TenantId, FirstName, LastName, Email, Phone, CountryCode char(2), DateOfBirth, IdDocType, IdDocNumberEnc varbinary(256) (encrypted) | IX(TenantId, Email) |
| `res.Reservations` | Booking header / confirmation | PropertyId, ConfirmationNo varchar(20) (from a SEQUENCE), BookerGuestId, ChannelId, ExternalRef nvarchar(64), Status, ArrivalDate, DepartureDate, CurrencyCode, TotalAmount, GuaranteeType, PaymentToken nvarchar(200), CancelledAtUtc, CancelReason (InTime/Late/NoShow/Modified) | UQ(PropertyId, ConfirmationNo); filtered UQ(ChannelId, ExternalRef) WHERE ExternalRef IS NOT NULL; IX(PropertyId, ArrivalDate) |
| `res.ReservationRooms` | One room stay | ReservationId, RoomTypeId, RoomId NULL (until assigned), RatePlanId, ArrivalDate, DepartureDate, Adults, Children, Status (Tentative/Confirmed/InHouse/CheckedOut/Cancelled/NoShow), HoldExpiresAtUtc, CheckedInAtUtc, CheckedOutAtUtc, RoomTypeName and RatePlanCode (snapshots), PolicySnapshotJson | IX(Status, ArrivalDate); IX(RoomId) |
| `res.ReservationNights` | **One row per night** | ReservationRoomId, StayDate, RoomTypeId, RoomId NULL, Price, Discount, OccupiesInventory bit | UQ(ReservationRoomId, StayDate); **filtered UQ(RoomId, StayDate) WHERE RoomId IS NOT NULL AND OccupiesInventory = 1** |
| `res.ReservationGuests` | Guests in a room | ReservationRoomId, GuestId, IsPrimary | UQ(ReservationRoomId, GuestId) |
| `res.ReservationStatusHistory` | Status log | ReservationRoomId, FromStatus, ToStatus, ChangedAtUtc, ChangedByUserId, Note | |
| `fin.TaxRates` | GST, tourism tax | PropertyId, Code, Percent decimal(9,4), PerNightAmount decimal(18,2), AppliesTo, ValidFrom, ValidTo | |
| `fin.Folios` | Bill | ReservationId, ReservationRoomId NULL, FolioNo, PayerGuestId, Status (Open/Closed), CurrencyCode, Balance (cached) | UQ(ReservationId, FolioNo) |
| `fin.FolioLines` | Posted charges, append-only | FolioId, BusinessDate, ReservationNightId NULL, ChargeType (Room/Extra/FnB/Fee/CancellationFee/NoShowFee/Adjustment), Description, Quantity decimal(18,4), UnitPrice, NetAmount, TaxAmount, TaxRateId, TaxPercent (snapshot), ReversesLineId NULL | IX(FolioId, BusinessDate) |
| `fin.Payments` | Deposits, payments, refunds | FolioId, Kind (Deposit/Payment/Refund), Method, Amount, CurrencyCode, ProviderRef, IdempotencyKey varchar(64), ReceivedAtUtc | UQ(IdempotencyKey) |
| `ops.HousekeepingLogs` | Room status changes | RoomId, FromStatus, ToStatus, ChangedAtUtc, UserId | IX(RoomId, ChangedAtUtc) |
| `chn.Channels` | Direct, OTA, GDS, agent | Code, Name, ChannelType, CommissionPercent decimal(9,4) | |
| `chn.ChannelMappings` | Local ↔ OTA codes | ChannelId, PropertyId, EntityType (RoomType/RatePlan), LocalId, ExternalCode | UQ(ChannelId, PropertyId, EntityType, ExternalCode) |
| `chn.ChannelMessages` | Inbox/outbox for OTA sync | ChannelId, Direction, MessageType (AriPush/BookingNotif), ExternalRef, PayloadJson, Status, Attempts, ReceivedAtUtc, ProcessedAtUtc, IdempotencyKey | UQ(ChannelId, IdempotencyKey); IX(Status, ReceivedAtUtc) |

## ERD

```mermaid
erDiagram
  Properties ||--o{ RoomTypes : has
  Properties ||--o{ Rooms : has
  RoomTypes ||--o{ Rooms : groups
  Rooms ||--o{ RoomBlocks : blocked_by
  Properties ||--o{ RatePlans : sells
  CancellationPolicies ||--o{ RatePlans : governs
  RatePlans ||--o{ RateCalendarDays : priced
  RoomTypes ||--o{ RoomTypeInventories : per_date
  Channels ||--o{ ChannelMappings : maps
  Channels ||--o{ Reservations : source
  Guests ||--o{ Reservations : books
  Reservations ||--|{ ReservationRooms : contains
  ReservationRooms ||--|{ ReservationNights : nights
  Rooms ||--o{ ReservationNights : occupies
  ReservationRooms ||--o{ ReservationGuests : registers
  Reservations ||--o{ Folios : billed
  Folios ||--o{ FolioLines : charges
  Folios ||--o{ Payments : settles
```

## Key design decisions

| Decision | Why | Seen in |
|---|---|---|
| Header → room stay → night lines | Per-night prices, room moves, partial cancellations | OCA folio/reservation/reservation.line; QloApps order/booking detail |
| One inventory row per room type per date with counters and a CHECK | A row the database can lock; fast availability search | OCA `pms.availability`; OFBiz `usedCapacity` per day |
| Filtered unique index on (RoomId, StayDate) | Final database-level guard against double-booking a room | Improvement over both QloApps and OCA, which check only in code |
| Stay dates as `date`, half-open `[Arrival, Departure)`, property time zone | No off-by-one errors across time zones | QloApps uses the overlap logic but stores datetime |
| Rates and restrictions as a per-date calendar (MinLos, CTA, CTD, StopSell) | Matches what channel managers send and receive | OCA availability plan rules; QloApps feature pricing |
| Snapshot names, prices and cancellation policy at booking | History must not change with master data | QloApps booking detail snapshots |
| Status + history table + cancel reason | Audit and penalty calculation | QloApps status history; OCA cancelled_reason |
| Folio lines append-only, corrected by reversal; tokens only for cards | Accounting integrity; PCI | Fixes OCA's plain-text card field |
| Channel mappings, ExternalRef unique per channel, idempotent inbox | OTAs resend booking messages | OCA external_reference/agency/commission |

## Concurrency and volume

- **Booking, in one transaction:** for the stay's dates in date order,
  `UPDATE rate.RoomTypeInventories SET Sold = Sold + 1 WHERE RoomTypeId = @t AND StayDate >= @a AND StayDate < @d
  AND Sold + Held + OutOfOrder < PhysicalRooms + OverbookLimit`. Rows affected must equal the number of
  nights, otherwise roll back. Then insert the reservation rows; the filtered unique index catches
  room-level conflicts. On PostgreSQL an alternative is
  `EXCLUDE USING gist (room_id WITH =, daterange(arrival, departure) WITH &&)`.
- **Cart holds:** increment `Held`, set `HoldExpiresAtUtc`; a job releases expired holds.
- **Cancel / no-show:** same transaction sets `OccupiesInventory = 0`, decrements `Sold` per night, posts the fee from the policy snapshot.
- **Hot rows:** peak dates of popular room types — keep transactions short; row version on Reservations for edits.
- **Largest tables:** ReservationNights, RateCalendarDays (plans × room types × ~730 days ahead), ChannelMessages (purge/partition after ~90 days). Revenue-management bulk updates are set-based and pushed out via the outbox.

## Pitfalls seen in real projects

- Availability checked only in application code with no locks, then an after-the-fact `is_back_order`/`overbooking` flag (QloApps, OCA).
- No FKs and no secondary indexes on the booking table (QloApps `htl_booking_detail`).
- `datetime` for date-only stays (QloApps).
- Weekday lists stored as text; per-cart overrides stored inside the pricing-rule table (QloApps).
- Room type modelled as an e-commerce product (QloApps on PrestaShop).
- Card details in a text column (OCA `credit_card_details`).

## Sources

- https://github.com/Qloapps/QloApps — `modules/hotelreservationsystem/classes` (HotelReservationSystemDb.php, HotelBookingDetail.php, HotelRoomTypeFeaturePricing.php)
- https://github.com/OCA/pms — `pms/models` (pms_reservation, pms_reservation_line, pms_availability, pms_availability_plan_rule, pms_folio, pms_cancelation_rule, pms_sale_channel)
- https://github.com/apache/ofbiz-applications — `datamodel/entitydef` (accounting, order, manufacturing entity models)
