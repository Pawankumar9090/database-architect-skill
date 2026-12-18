# Domain reference: School ERP + LMS

Based on reading the actual schemas of **Canvas LMS** (Instructure), **Moodle** (+ attendance plugin),
**Open edX**, **Gibbon** (K-12 school platform), **OpenEMIS** (education-ministry EMIS) and **Fedena**
(multi-school ERP) — research done December 2026. Adapt to the project's discovery answers.

Conventions: SQL Server + EF Core, PascalCase plural tables, PK `Id` int (bigint where marked),
tenant key `SchoolId` with a FK to `org.Schools` on every tenant-owned table, EF global query filter on
`SchoolId`, every unique/business index starts with `SchoolId` (unless already scoped by a parent that
belongs to one school). Money `decimal(18,2)`, marks `decimal(6,2)`, UTC `datetime2`, `date` for dates.
Standard audit/soft-delete/row-version columns are implied.

## Questions that change this model

1. One school per database, or many schools (and school chains/trusts with branches)?
2. Attendance: daily or per period? Which grades use which mode? Store every mark or only absences?
3. Results: marks, grades or both? Weighted terms? Must a published report card never change?
4. Fees: per class, per category (staff child, RTE, sibling), per student? Installments? Late fines?
   Partial and split payments? Online gateway?
5. Promotion rules: automatic year rollover? Detention? Mid-year transfers between sections or schools?
6. Guardians: can one guardian have several children in the school? Separated parents? Who pays?
7. LMS needed (assignments, submissions, online tests), or ERP only?

## Modules (one SQL schema each)

`org` (tenant) · `acad` (year, class, enrollment) · `people` · `tt` (timetable) · `att` (attendance) ·
`exam` · `fee` · `trn` (transport) · `doc` (documents, ID cards) · `comm` (messages) · `lms`.

## Tables

### org
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `org.Organizations` | Chain / trust owning several schools | Name nvarchar(200) | |
| `org.Schools` | **Tenant root** | OrganizationId NULL, Code varchar(20), Name, TimeZoneId varchar(64), CurrencyCode char(3), Status | UQ(Code) |
| `org.Campuses` | Branches | SchoolId, Code, Name, Address | UQ(SchoolId, Code) |
| `org.NumberSequences` | Gapless per-school numbers (receipts, invoices, admissions) | SchoolId, SequenceKey varchar(40), Prefix, NextValue bigint | UQ(SchoolId, SequenceKey); increment with `UPDLOCK` in the same transaction |

### acad
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `acad.AcademicYears` | Session | SchoolId, Name nvarchar(20), StartDate, EndDate, Status (Upcoming/Current/Closed), SequenceNo | UQ(SchoolId, Name); filtered UQ(SchoolId) WHERE Status = Current |
| `acad.Terms` | Terms / semesters | SchoolId, AcademicYearId, Name, StartDate, EndDate, MarksCloseDate NULL | UQ(AcademicYearId, Name) |
| `acad.CalendarDays` | Working days, holidays, rotation day | SchoolId, AcademicYearId, Date, DayType (Working/Holiday/HalfDay), RotationDayNo NULL | UQ(SchoolId, Date) |
| `acad.GradeLevels` | "Class 5" — **not tied to a year** | SchoolId, Name, SequenceNo | UQ(SchoolId, Name); UQ(SchoolId, SequenceNo) |
| `acad.Sections` | "5-A" in one year | SchoolId, AcademicYearId, CampusId, GradeLevelId, Name nvarchar(20), ClassTeacherStaffId NULL, Capacity NULL, NextSectionId NULL (promotion map) | UQ(AcademicYearId, GradeLevelId, Name) |
| `acad.Subjects` | Subject master | SchoolId, Code, Name, Kind (Scholastic/CoScholastic) | UQ(SchoolId, Code) |
| `acad.ClassSubjects` | Curriculum per grade per year | SchoolId, AcademicYearId, GradeLevelId, SubjectId, IsElective, PeriodsPerWeek | UQ(AcademicYearId, GradeLevelId, SubjectId) |
| `acad.TeacherAssignments` | Who teaches what | SchoolId, SectionId, ClassSubjectId, StaffId, Role, FromDate, ToDate NULL | UQ(SectionId, ClassSubjectId, StaffId, FromDate) |
| `acad.StudentEnrollments` | **Student ↔ section, one row per year — never overwrite** | SchoolId, StudentId, AcademicYearId, GradeLevelId, SectionId, RollNo NULL, Status (Active/Promoted/Detained/TransferredOut/Withdrawn/Graduated), StartDate, EndDate NULL, PreviousEnrollmentId NULL, ExitReason | Filtered UQ(StudentId, AcademicYearId) WHERE Status = Active; IX(SectionId, Status) INCLUDE(StudentId, RollNo) |
| `acad.StudentSubjects` | Elective choices | SchoolId, StudentEnrollmentId, ClassSubjectId | UQ(both) |

### people
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `people.Students` | Student master | SchoolId, AdmissionNo varchar(30), FirstName, LastName, DateOfBirth, Gender, Status (Applicant/Active/Left/Alumni), AdmissionDate, LeftDate NULL, StudentCategoryId NULL, PhotoBlobKey varchar(300) NULL, UserId NULL | UQ(SchoolId, AdmissionNo); IX(SchoolId, LastName, FirstName) |
| `people.Guardians` | Parents / guardians | SchoolId, FullName, Phone varchar(20), Email, Occupation, UserId NULL | IX(SchoolId, Phone) |
| `people.StudentGuardians` | **Many-to-many with per-link flags** | SchoolId, StudentId, GuardianId, Relationship, ContactPriority, IsFeePayer, CanPickup, ReceivesSms, HasPortalAccess | UQ(StudentId, GuardianId) |
| `people.Staff` | Staff | SchoolId, EmployeeNo, FullName, Designation, DepartmentId NULL, JoinDate, LeaveDate NULL, UserId NULL | UQ(SchoolId, EmployeeNo) |
| `people.UserSchoolRoles` | One login, roles in several schools | UserId, SchoolId, RoleId, CampusId NULL | UQ(UserId, SchoolId, RoleId) |

### tt (timetable)
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `tt.Periods` | Bell schedule periods | SchoolId, BellScheduleId, PeriodNo, StartTime time, EndTime time, Type | UQ(BellScheduleId, PeriodNo) |
| `tt.TimetableSlots` | Who teaches what, when | SchoolId, SectionId, RotationDayNo, PeriodId, ClassSubjectId, StaffId, RoomId NULL, EffectiveFrom, EffectiveTo NULL | UQ(SectionId, RotationDayNo, PeriodId, EffectiveFrom); IX(StaffId, RotationDayNo, PeriodId) for clash checks |

### att (attendance)
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `att.AttendanceStatuses` | P, A, L, HD… | SchoolId, Code varchar(4), Name, PresentWeight decimal(3,2) (1, 0.5, 0), IsDefault | UQ(SchoolId, Code) |
| `att.AttendanceModes` | Daily or period-wise per grade per year | SchoolId, AcademicYearId, GradeLevelId, Mode (Daily/Period), SessionsPerDay | UQ(AcademicYearId, GradeLevelId) |
| `att.AttendanceSessions` (bigint) | **Register header: "attendance was taken"** | SchoolId, AcademicYearId, SectionId, AttendanceDate, PeriodId NULL (NULL = daily), TakenByStaffId, TakenAtUtc, Status (Draft/Submitted/Locked) | UQ(SectionId, AttendanceDate, PeriodId) |
| `att.AttendanceRecords` (bigint) | **Exceptions only — no row means Present** | SchoolId, AttendanceSessionId, StudentId, AttendanceDate (denormalized), StatusId, Remark NULL | UQ(AttendanceSessionId, StudentId); IX(SchoolId, StudentId, AttendanceDate) INCLUDE(StatusId) |
| `att.StudentAttendanceMonthly` | Summary for reports | SchoolId, StudentId, AcademicYearId, MonthStart, WorkingSessions, PresentSessions decimal(6,1) | UQ(StudentId, MonthStart) |

### exam
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `exam.GradeScales` / `GradeScaleBands` | A1, A2, B1… | SchoolId, Name / GradeScaleId, MinPercent, MaxPercent decimal(5,2), Grade, GradePoint decimal(4,2), IsPass | UQ(GradeScaleId, Grade) |
| `exam.Exams` | Exam / assessment | SchoolId, AcademicYearId, TermId NULL, Name, WeightagePercent, GradeScaleId, Status (Draft/MarksEntry/Locked/Published), PublishedAtUtc | UQ(AcademicYearId, Name) |
| `exam.ExamSubjects` | Paper per grade per subject | SchoolId, ExamId, GradeLevelId, ClassSubjectId, ExamDate NULL, MaxMarks, PassMarks | UQ(ExamId, GradeLevelId, ClassSubjectId) |
| `exam.StudentMarks` | Raw marks | SchoolId, ExamSubjectId, StudentId, StudentEnrollmentId, MarksObtained NULL, ResultFlag (Present/Absent/Exempt/Medical), MaxMarksAtEntry (snapshot), GradeBandId NULL, EnteredByStaffId | UQ(ExamSubjectId, StudentId); IX(StudentId) |
| `exam.StudentMarkHistory` | Append-only changes | StudentMarkId, OldMarks, NewMarks, Reason, ChangedByUserId, ChangedAtUtc | IX(StudentMarkId, ChangedAtUtc) |
| `exam.ReportCards` | **Published snapshot** | SchoolId, StudentEnrollmentId, StudentId, ExamId/TermId, Version, Status (Draft/Published/Revoked), TotalMarks, Percentage, Grade, Rank NULL, Result, SnapshotJson, PolicyHash char(64), PdfBlobKey, PublishedAtUtc | Filtered UQ(StudentEnrollmentId, ExamId) WHERE Status = Published |

### fee
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `fee.FeeHeads` | Tuition, transport, lab… | SchoolId, Code, Name, Kind (Recurring/OneTime/Transport/Fine), IsRefundable | UQ(SchoolId, Code) |
| `fee.Installments` | Due schedule | SchoolId, AcademicYearId, Name, DueDate, SequenceNo | UQ(AcademicYearId, Name) |
| `fee.FeeStructures` / `FeeStructureItems` | Fees per grade (+ category) per year | SchoolId, AcademicYearId, GradeLevelId, StudentCategoryId NULL / FeeStructureId, FeeHeadId, InstallmentId, Amount | UQ(AcademicYearId, GradeLevelId, StudentCategoryId); UQ(FeeStructureId, FeeHeadId, InstallmentId) |
| `fee.ConcessionTypes` / `StudentConcessions` | Scholarships, sibling, staff | SchoolId, Name, Mode (Percent/Fixed), Value, FeeHeadId NULL / StudentId, AcademicYearId, ConcessionTypeId, ApprovedByUserId, ApprovedAtUtc | UQ(StudentId, AcademicYearId, ConcessionTypeId, FeeHeadId) |
| `fee.LateFineRules` | Late fines | SchoolId, AcademicYearId, GraceDays, Mode (PerDay/Flat/Slab), Amount, MaxAmount NULL | |
| `fee.Invoices` | Fee demand | SchoolId, InvoiceNo varchar(30), StudentId, StudentEnrollmentId, AcademicYearId, InstallmentId NULL, IssueDate, DueDate, GrossAmount, ConcessionAmount, FineAmount, NetAmount, PaidAmount (cached), Status | UQ(SchoolId, InvoiceNo); IX(SchoolId, StudentId, Status); filtered IX(SchoolId, DueDate) WHERE Status IN (Issued, PartiallyPaid) |
| `fee.InvoiceLines` | **Snapshot of fee head and amount** | SchoolId, InvoiceId, FeeHeadId, FeeHeadName, SourceFeeStructureItemId NULL, Amount, ConcessionAmount, NetAmount | IX(InvoiceId) |
| `fee.Payments` | Receipt | SchoolId, ReceiptNo varchar(30), StudentId, PayerGuardianId NULL, Amount, Mode, PaidAtUtc, Status (Pending/Success/Failed/Reversed), GatewayName, GatewayTxnId | UQ(SchoolId, ReceiptNo); filtered UQ(GatewayName, GatewayTxnId) WHERE GatewayTxnId IS NOT NULL (idempotent callbacks) |
| `fee.PaymentAllocations` | One payment across several invoices | SchoolId, PaymentId, InvoiceId, InvoiceLineId NULL, Amount | IX(InvoiceId) |
| `fee.PaymentReversals` | Bounced cheques, refunds | SchoolId, PaymentId, Amount, Reason, ReversedAtUtc | |

### trn, doc, comm, lms
| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `trn.Vehicles` | Buses | SchoolId, RegistrationNo, Capacity, DriverStaffId NULL, FitnessExpiry, InsuranceExpiry | UQ(SchoolId, RegistrationNo) |
| `trn.Routes` / `RouteStops` | Routes and stops | SchoolId, AcademicYearId, Code, Name, VehicleId / RouteId, StopName, SequenceNo, PickupTime, DropTime, Latitude/Longitude decimal(9,6), Fare | UQ(AcademicYearId, Code); UQ(RouteId, SequenceNo) |
| `trn.StudentTransportAssignments` | Who rides where | SchoolId, StudentId, AcademicYearId, RouteStopId, Direction, FromDate, ToDate NULL | Filtered UQ(StudentId, AcademicYearId) WHERE ToDate IS NULL |
| `doc.StudentDocuments` / `StaffDocuments` | Documents (explicit FKs, not polymorphic) | SchoolId, OwnerId, DocumentTypeId, DocumentNo, IssueDate, ExpiryDate, BlobKey, VerifiedByUserId NULL | |
| `doc.IdCards` | Issued ID cards | SchoolId, StudentId NULL / StaffId NULL (CHECK exactly one), AcademicYearId, CardNo, TemplateId, PrintedDataJson (snapshot), QrToken char(32), IssuedAtUtc, Status, ReplacesIdCardId NULL | UQ(SchoolId, CardNo); UQ(QrToken) |
| `comm.Templates` | SMS/email/WhatsApp templates | SchoolId, Code, Channel, Body, ProviderTemplateId | UQ(SchoolId, Code, Channel) |
| `comm.Messages` / `MessageRecipients` (bigint) | Sent messages and per-recipient status | SchoolId, Category, Body, TargetType, ScheduledAtUtc / MessageId, UserId/GuardianId, StudentId, Channel, Destination, Status, ProviderMessageId, SentAtUtc, ReadAtUtc | IX(MessageId, Status); IX(UserId, ReadAtUtc) |
| `lms.Assignments` | Homework / assignments | SchoolId, SectionId, ClassSubjectId, TermId, Title, DueAtUtc, MaxPoints, IsPublished | |
| `lms.Submissions` / `SubmissionAttempts` | Latest state + attempt history | SchoolId, AssignmentId, StudentId, AttemptNo, SubmittedAtUtc, Score NULL, GradedAtUtc, PostedAtUtc | UQ(AssignmentId, StudentId) |

## ERD (core)

```mermaid
erDiagram
  Schools ||--o{ AcademicYears : has
  Schools ||--o{ GradeLevels : defines
  Schools ||--o{ Students : admits
  Schools ||--o{ Staff : employs
  AcademicYears ||--o{ Sections : has
  GradeLevels ||--o{ Sections : "split into"
  GradeLevels ||--o{ ClassSubjects : curriculum
  Subjects ||--o{ ClassSubjects : "taught as"
  Sections ||--o{ TeacherAssignments : staffed
  Staff ||--o{ TeacherAssignments : teaches
  Students ||--o{ StudentEnrollments : "one per year"
  Sections ||--o{ StudentEnrollments : contains
  StudentEnrollments |o--o| StudentEnrollments : previous
  Students ||--o{ StudentGuardians : has
  Guardians ||--o{ StudentGuardians : of
  Sections ||--o{ AttendanceSessions : register
  AttendanceSessions ||--o{ AttendanceRecords : exceptions
  Exams ||--o{ ExamSubjects : papers
  ExamSubjects ||--o{ StudentMarks : scores
  StudentEnrollments ||--o{ ReportCards : "published snapshot"
  FeeStructures ||--o{ FeeStructureItems : lines
  StudentEnrollments ||--o{ Invoices : billed
  Invoices ||--o{ InvoiceLines : lines
  Payments ||--o{ PaymentAllocations : split
  Invoices ||--o{ PaymentAllocations : settles
```

## Key design decisions

| Decision | Why | Seen in |
|---|---|---|
| `SchoolId` on every tenant table, leading every unique/business index; EF global filter | Isolation, and tenant queries stay index seeks | Canvas `root_account_id` + UQ(root_account_id, id). Fedena did it wrong: `school_id` indexed alone |
| Organization → School → Campus as explicit tables | School chains without a generic tree | Canvas sub-accounts; Moodle `context.path` |
| Grade level independent of year; section per year with `NextSectionId` | Clean year rollover and promotion | Gibbon `gibbonYearGroup` vs `gibbonFormGroup.gibbonFormGroupIDNext` |
| One enrollment row per student per year with status, dates and `PreviousEnrollmentId` | Promotion/transfer history; old marksheets stay correct | Gibbon, OpenEMIS `previous_institution_student_id`, Canvas `workflow_state` |
| Guardian many-to-many with per-link flags | Siblings, separated parents, several payers | Gibbon `gibbonFamilyAdult`; Canvas observers |
| Attendance = register header + exception rows; mode per grade per year | Proves attendance was taken; far fewer rows | OpenEMIS marked records/absence details/mark types; Moodle attendance sessions |
| Raw marks → published `ReportCards` snapshot with `PolicyHash` and version | Published results never change silently; staleness detectable | Moodle raw/final grades; Canvas posted vs unposted; edX `grading_policy_hash` |
| Append-only mark history; marks close date per term | Re-evaluation disputes | Moodle `grade_grades_history`, `locktime`; Canvas `grading_periods.close_date` |
| Invoice lines copy fee head name and amount; payments split via allocations | Fee changes don't rewrite issued invoices; partial and split payments | Gibbon `gibbonFinanceInvoiceFee`; Fedena `fee_collection_particulars` |
| Per-school unique receipt/invoice numbers; unique gateway transaction ID | Audit compliance; idempotent gateway callbacks | Gap seen: Fedena `receipt_no` not unique |
| Real FKs everywhere; `Restrict` delete (no cascade from AcademicYear) | No orphans, no mass deletion | Gibbon has zero FKs; OpenEMIS retrofitted 1,000+ FKs and cascades from the year |
| bigint only on hot tables; decimal for marks and money | Overflow and rounding | edX "primary key will need to be large"; Canvas/edX float scores |

## Volume hot spots

- **Attendance** is the biggest table. Example: 2,000 students × 220 days × 8 periods ≈ 3.5M rows a
  year per school if every mark is stored; across 500 schools that is ~1.76B rows a year. Exception-only
  rows cut this by roughly 90%+ (only absent/late rows are stored). Also:
  - bigint keys, narrow rows; "who took it and when" lives on the session header.
  - Nonclustered PK; cluster on `(SchoolId, AttendanceDate, AttendanceSessionId, StudentId)`.
  - Partition by `AttendanceDate` monthly at large scale (partition-aligned unique indexes must include the date).
  - Reports read `StudentAttendanceMonthly`, never raw rows. Save a whole register in one set-based upsert.
- **MessageRecipients / notifications:** bigint, partition weekly or monthly, purge after N months (Canvas partitions `messages` weekly).
- **StudentMarkHistory:** grows without bound; index `(StudentMarkId, ChangedAtUtc)`.
- **LMS progress:** one latest-state row per (student, item); history only for graded items (edX keeps history only for problems "so the table doesn't explode").
- **Bus GPS pings:** keep out of OLTP; store current location only, history in time-series storage.

## Pitfalls seen in real projects

1. No FKs, then retrofitting them with checks disabled (Gibbon; OpenEMIS).
2. Natural keys without unique indexes → duplicate enrollments, marks, receipts (Gibbon enrolment, Moodle `attendance_log`, Fedena `exam_scores`, `admission_no`, `receipt_no`).
3. Global uniqueness that breaks multi-tenancy (Gibbon `gibbonSchoolYear.name` unique across all schools).
4. Comma-separated ID lists and repeated columns (Gibbon `…IDList`, `Tutor2/3`).
5. Polymorphic references without integrity (Canvas `context_type`, Gibbon `foreignTable`, Fedena `receiver_type`).
6. Overwriting the student's current class and copying rows into archive tables (Fedena `students.batch_id`, `archived_students`).
7. Money as strings and scores as float (Fedena `bus_fare`; Canvas/edX float scores).
8. Photos stored as blobs in the student row (Fedena `photo_data`).
9. Cascade delete from academic year to results (OpenEMIS).
10. Unix-integer timestamps and generic `customint1..8` columns (Moodle).

## Sources

- https://github.com/instructure/canvas-lms — `db/migrate/20101210192618_init_canvas_db.rb`, `app/models/enrollment.rb`, `gems/canvas_partman`; https://github.com/instructure/switchman
- https://github.com/moodle/moodle — `public/lib/db/install.xml`, logstore `install.xml`
- https://github.com/danmarsden/moodle-mod_attendance — `db/install.xml`
- https://github.com/openedx/edx-platform — student, courseware, grades models
- https://github.com/GibbonEdu/core — `gibbon.sql`
- https://github.com/openemis/core — migrations and AcademicPeriod/Institution models
- https://raw.githubusercontent.com/projectfedena/fedena/master/db/schema.rb
