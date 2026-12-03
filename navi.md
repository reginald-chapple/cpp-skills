# Fleet (Business Navi) — Implementation Specification & Sequential Slice Plan

## 1. Product Vision & Scope Boundaries

**Fleet** is the **single-organization, multi-team business edition of Navi** built as a `.NET 10` (`net10.0`, C# 14) Modular Monolith on **ASP.NET Core MVC** (no Blazor), **PostgreSQL**, **Redis**, and **RustFS**. *(Note: This specification supersedes the retired `docs/CONCEPT.md` asset-turnaround draft.)*

**Core Thesis:** Operators on a floor, line, warehouse, or site wearing earbuds can execute checklists, count inventory, capture tasks, and leave async handoff notes for colleagues without stopping work to stare at or type on screens—while giving Team Leads, reporting managers (`ParentPosition`), and administrators structured operational governance, assignment control, and audit visibility.

### Non-Negotiable Architectural & Product Guardrails

1. **Pure ASP.NET Core MVC + ES Modules (Zero Blazor):**
   - Server-rendered Razor `.cshtml` Views + strongly typed ViewModels + authenticated JSON API endpoints (`/api/navi/*`) + framework-free ES modules (`wwwroot/js/navi-audio.js`, `wwwroot/js/navi-hud.js`).
   - Zero Blazor Server SignalR circuits, zero WebAssembly bundles, and zero Fluent UI Blazor component dependencies.
2. **100% Deterministic Voice & Phrase Mapping (Zero AI in v1):**
   - No external LLM calls (`GEMINI_API_KEY` is not used). All command recognition, step value capture, task creation, checklist building, and note routing run through deterministic C# `PhraseMapper`, `SpokenNumberParser`, and structured prefix grammar (`UtteranceParser`), paired with client-side Web Audio VAD / Web Speech STT / typed input and `MediaRecorder` raw audio capture.
   - Where deterministic parsing reaches natural-language limits, the system fails safely (prompting with the expected syntax or preserving raw audio) and explicitly documents **AI Escalation Boundaries** (Section 4 & per-slice notes) so any future AI addition is justified by real limits rather than guesswork.
3. **Async Person-to-Person Notes — Never Chat:**
   - Notes to colleagues are addressed strictly via **`Position + Full Name`** (e.g., *"Maintenance Lead Marcus Chen"*) or via **personal quick-reach aliases** inside an **opt-in Contact List** (`Org Search -> Select -> Request -> Accept / Reject`).
   - Replies, threads, channels, and presence indicators remain strictly forbidden. Recipients can listen/read, **Acknowledge / Archive**, or **Convert to Unassigned Task**.
4. **Explicit Permission-Gated Assignment & Hierarchical Visibility:**
   - Any active member can create **unassigned tasks**; assigning tasks to members requires explicit seat permission (`navi.tasks.assign`).
   - **Organization-wide** and **Team-scoped** checklist templates (`Standard`, `Inspection`, `Safety`, `Inventory`) are **assigned** to operators by permission (`navi.runs.assign`). **Personal** templates and On-Demand lists created by a member are **self-selected and self-assigned**.
   - Live and completed checklist runs (including `Flagged` runs and Markdown/Inventory reports) are visible strictly to **`Operator + Team Lead + ParentPosition reporting chain`** (plus `org.admin`).

---

## 2. System Architecture & Infrastructure Topology

### 2.1 Runtime Stack

| Layer | Technology | Role in Business Navi |
| :--- | :--- | :--- |
| **Web Host & API (`src/Fleet.Host`)** | `.NET 10` ASP.NET Core MVC | Razor `.cshtml` views, cookie auth (`Fleet.Auth`), antiforgery, security headers, `/api/navi/*` JSON endpoints |
| **Organization Module (`Fleet.Modules.Organization`)** | `.NET 10` Class Library + EF Core (`organization` schema) | Single-use `/Setup/BootstrapAdmin`, `Team`, `Position` (`IsTeamLead`, `ParentPositionId`), `Member`, `PositionPermission`, visibility graph |
| **Navi Module (`Fleet.Modules.Navi`)** | `.NET 10` Class Library + EF Core (`navi` schema) | Contacts & aliases, `PhraseMapper` + `UtteranceParser`, per-member `VoiceSessionEngine`, Notes, Tasks, CheckMate Templates & Runs (`Standard`, `Inspection`, `Safety`, `Inventory`) |
| **Relational Database** | **PostgreSQL 18** (`Npgsql`, SQLite for ephemeral tests) | Transactional persistence across `organization` and `navi` schemas |
| **Distributed Cache & State** | **Redis 8** (`StackExchange.Redis`) | Per-member `VoiceSessionEngine` / `PendingVoiceAction` session cache, cached `Operator + Team Lead + ParentPosition` visibility sets, cached Contact Alias lookup maps, and rate-limit counters |
| **Voice Audio Object Store** | **RustFS** (S3-compatible, local confined dir in dev/tests) | Stores magic-byte-validated raw voice-note recordings (`navi-audio` bucket) so `fleet-host` runs with `read_only: true` container rootfs |
| **Client Audio Engine (`navi-audio.js`)** | Browser Web Audio API + `MediaRecorder` + Web Speech STT + `speechSynthesis` + `WakeLock` + `MediaSession` | RMS Voice Activity Detection (VAD), Push-to-Talk, hard `350ms` speaker echo-gate, earbud play/next/prev hooks, and `fetch` turn uploads |

### 2.2 Modular Monolith Assembly & Dependency Boundaries

Enforced mechanically by reflection tests ([ArchitectureBoundaryTests.cs](file:///Users/reginaldchapple/Developer/Fleet/tests/Fleet.Organization.Tests/ArchitectureBoundaryTests.cs)):
- `Fleet.Modules.Navi.Contracts` references **only** `Fleet.SharedKernel` (zero EF Core, Npgsql, Redis, S3, or `Fleet.Host` references).
- `Fleet.Modules.Navi` keeps `NaviDbContext`, domain entities, services, and storage/cache adapters `internal`, exporting **only** `NaviModuleExtensions` publicly.
- `Fleet.Modules.Navi` accesses Organization data **exclusively** through `Fleet.Modules.Organization.Contracts` (`IOrganizationModule`, `PermissionCodes`) — never touching `OrganizationDbContext`.

```text
Fleet.slnx
src/
  BuildingBlocks/
    Fleet.SharedKernel/                       # Entity, Result<T>, DomainError
  Modules/
    Organization/
      Fleet.Modules.Organization.Contracts/   # IOrganizationModule, PermissionCodes, MemberDirectory & Visibility DTOs
      Fleet.Modules.Organization/             # Internal OrganizationDbContext ("organization" schema), Identity, Hierarchy
    Navi/
      Fleet.Modules.Navi.Contracts/           # INaviModule, Voice/Contact/Note/Task/Checklist DTOs & Commands
      Fleet.Modules.Navi/                     # Internal Domain, PhraseMapper, UtteranceParser, NaviDbContext ("navi" schema),
                                              # Redis session/alias cache, RustFS/local audio storage
  Fleet.Host/                                 # MVC Controllers, /api/navi/* JSON endpoints, Razor Views, wwwroot/{css,js}
tests/
  Fleet.Organization.Tests/                   # Org invariants, hierarchy visibility, permission catalog & boundary tests
  Fleet.Navi.Tests/                           # PhraseMapper, UtteranceParser, Contacts, Notes, Tasks, Runs & MVC/API tests
```

---

## 3. Domain Rules, Permissions & Visibility Matrix

### 3.1 Canonical `PositionPermission` Catalog (`PermissionCodes`)

Replaces the retired `ops.*` placeholder codes with explicit Business Navi capabilities while keeping baseline hands-free capture open to every active authenticated `Member`:

| Permission Code | Display Name | Granted Authority |
| :--- | :--- | :--- |
| `org.admin` | Organization Administrator | Full administrative control across organization structure, users, permissions, and org-wide Navi oversight. |
| `org.teams.manage` | Manage Teams & Positions | Create, rename, re-parent, designate `IsTeamLead`, and edit permissions on teams & positions. |
| `org.users.manage` | Manage Users & Seats | Provision login accounts, issue temporary passwords, suspend users, and reassign member seats. |
| `navi.templates.org.manage` | Manage Org Checklist Templates | Create, edit, reorder, and archive **Organization-wide** templates (`Standard`, `Inspection`, `Safety`, `Inventory`). |
| `navi.templates.team.manage` | Manage Team Checklist Templates | Create, edit, reorder, and archive **Team-scoped** templates for teams where the member holds an active seat. |
| `navi.tasks.assign` | Assign Member Tasks | View the unassigned task pool and assign/reassign `TaskItem`s to organization members. |
| `navi.runs.assign` | Assign Template Runs | Assign/dispatch Organization-wide and Team-scoped `ChecklistTemplate` runs to target operators. |

**Baseline Capabilities (Every Active `Member`, Zero Extra Permissions Needed):**
- Use the Hands-Free Voice HUD and Glanceable Pocket UI.
- Search org directory (`Position + Full Name`), send/accept/reject Contact Requests, and manage personal Contact Aliases.
- Record personal voice/text notes and send async notes to colleagues via `Position + Full Name` or Contact Alias; acknowledge/convert received notes.
- Create **unassigned** `TaskItem`s; execute and complete tasks assigned to self (`"Walk me through my tasks"`, `"Task complete"`).
- Create, self-select, and self-assign **Personal** `ChecklistTemplate`s and ad-hoc **On-Demand** checklists; execute assigned Org/Team `ChecklistRun`s.

### 3.2 Opt-In Contacts & Recipient Resolution (`Position + Full Name` + Quick Aliases)

1. **Contact Request Workflow (`Org Search -> Select -> Request -> Accept / Reject`):**
   - Operator searches active members by name (`GET /api/navi/contacts/org-search?q=...`), displaying each candidate's `DisplayName`, `TeamName`, and assigned `Position` title(s).
   - Selecting a colleague creates a `ContactRequest` (`Pending`, unique active pair constraint preventing spam/duplicates; self-requests rejected).
   - Target colleague accepts (`Accepted`) or rejects (`Rejected`). Accepting establishes a `ContactLink` where each side independently maintains their own `ContactAliasSet` (`AliasesCsv`, e.g., `"marcus,marc,cooler lead"`, case-insensitive unique per owner).
2. **Deterministic Recipient Matching Order:**
   - **Priority 1 — Owner's Accepted Contact Aliases:** Exact normalized match against the caller's Redis-cached alias map (`O(1)` lookup).
   - **Priority 2 — Canonical `Position + Full Name`:** Exact normalized match against `<Position.Name> <Member.DisplayName>` across active organization members (supporting any active seat held by that member).
   - **Disambiguation / Rejection:** Bare first names that are *not* in the caller's accepted Contact Aliases are never guessed—Navi replies deterministically: *"Recipient not matched. Use Position plus Full Name, or add an alias in Contacts."*
   - **Repeat-Back Canonicalization:** Regardless of how matched, repeat-back always speaks the full canonical target before saving: *"Note for Maintenance Lead Marcus Chen: 'Cooler door seal is torn.' Confirm?"*

### 3.3 Checklists (`Standard`, `Inspection`, `Safety`, `Inventory`), Scopes & Visibility

| Dimension | Rule |
| :--- | :--- |
| **Checklist Kinds** | `Standard` (procedural SOP), `Inspection` (compliance `PassFail`/bounds), `Safety` (`IsRequired` items **cannot** be skipped), **`Inventory`** (stock counting with `ItemCode`, `Unit`, `MinValue` reorder par, `MaxValue` capacity, automatic variance & below-par flagging). |
| **Template Scopes & Assignment** | **`Organization`** & **`Team`**: Runs are **assigned** (`OperatorMemberId`, `AssignedByMemberId`) by holders of `navi.runs.assign` (or `org.admin`).<br>**`Personal`** (user-created templates & On-Demand lists): **Self-selected and self-assigned** (`OperatorMemberId = OwnerMemberId`) anytime by the creator. |
| **Run & Report Visibility** | Strictly **`Operator + Team Lead + ParentPosition`** (+ `org.admin`):<br>1. `run.OperatorMemberId == viewer`<br>2. `viewer` holds an active `IsTeamLead == true` seat on the operator's `Team`(s) or `run.TeamId`<br>3. `viewer` holds an active `Position` that is an ancestor via `ParentPositionId` (1..N hops, including cross-team reporting) of any active `Position` held by `run.OperatorMemberId`<br>4. `viewer` holds `org.admin`. |

---

## 4. Deterministic Grammar & Documented AI Escalation Boundaries

Because v1 runs with **zero AI**, every voice/text turn passes through deterministic C# parsing. Below is the exact contract of what deterministic rules handle today versus **where deterministic parsing meets its limits and AI is documented as needed** for Phase 2:

| Capability | v1 Deterministic Mechanism (`0` AI) | Documented Limit (Where AI Is Needed Next) |
| :--- | :--- | :--- |
| **Audio-to-Text (STT)** | Browser Web Speech API (`SpeechRecognition`) for live utterances + `MediaRecorder` saving raw `.webm`/`.ogg` audio on Voice Notes + typed/chip fallback. | **Limit #1 — Cross-Browser / Noisy-Floor STT:** iOS PWA/Firefox Web Speech inconsistencies, heavy shop-floor machinery noise, and domain jargon transcription errors require a server-side acoustic model (e.g., Whisper / Gemini Audio). |
| **Run Control Commands** | `PhraseMapper` exact/prefix/suffix normalization (`"task complete"`, `"guidance"`, `"pass"`, `"fail"`, `"yes"`, `"cancel"`, `"skip item"`, `"repeat"`, `"walk me through my tasks"`, `"pause navi"`). | *None — deterministic matching remains superior to LLMs here permanently so steps never close by hallucination.* |
| **Note & Task Capture** | Explicit prefix grammar in `UtteranceParser`:<br>- `"Note: <body>"` / `"Voice note: <body>"`<br>- `"Note for <Alias \| Position + Full Name>: <body>"`<br>- `"Create task: <title>"` | **Limit #2 — Unprefixed Natural Rambling & Multi-Intent:** Utterances like *"Hey remind someone to order cooler gaskets and let Maintenance Lead Marcus Chen know unit two is icing up"* fail prefix grammar and require structured LLM intent splitting. |
| **Recipient Matching** | Exact normalized match on caller's Contact Aliases or `<Position> <Full Name>`. | **Limit #3 — Phonetic / Homophone Name Drift:** STT transcribing *"Maintenance Lead Jon Smyth"* as *"Maintenance Lead John Smith"* misses exact normalization unless aliased; phonetic/LLM fuzzy candidate ranking over active org directory solves this. |
| **On-Demand Checklist Creation** | Prefix grammar `"Create checklist <Title>: <step 1>, <step 2>, ..."` splitting steps on `,` / `;` / `" then "`. | **Limit #4 — Spoken Response-Type & Par Inference:** Saying *"Create inventory list Walk-In Dairy: whole milk min 6 gallons, heavy cream min 4 quarts"* creates plain steps in v1 unless configured in UI; LLM schema extraction is needed to infer `ResponseType = Number`, `MinValue = 6`, `Unit = "gallons"` from natural speech. |
| **Inventory & Step Values** | `SpokenNumberParser` (`"38"`, `"thirty eight"`, `"12.5"`) mapped onto the currently active item's `ResponseType`. | **Limit #5 — Out-of-Order / Compound Inventory Utterances:** Saying *"Twelve cases intact, two damaged, skip dry shelf"* in one breath cannot map onto a single scalar step without structured entity extraction. |

> **Built-In Empirical Telemetry (`navi.unmatched_utterances`):** Whenever a non-empty utterance misses both `PhraseMapper` and `UtteranceParser`, Navi replies with a concise syntax hint and increments categorized unmatched-reason counters (plus optional bounded opt-in diagnostic samples) so Phase 2 AI investments target proven bottlenecks.

---

## 5. Verification Gates & Agent Skills Policy

### 5.1 Mandatory End-of-Slice Gates

Per [AGENTS.md](file:///Users/reginaldchapple/Developer/Fleet/AGENTS.md) and [package.json](file:///Users/reginaldchapple/Developer/Fleet/package.json), **no slice is complete** until all of the following exit `0`:
1. `npm run format:check` (`@biomejs/biome` across JS/MJS/CSS/JSON + `dotnet format Fleet.slnx --verify-no-changes` enforcing root [.editorconfig](file:///Users/reginaldchapple/Developer/Fleet/.editorconfig)).
2. `npm run build` (`dotnet build Fleet.slnx -warnaserror --nologo` with SDK analyzers, `Meziantou.Analyzer`, and [CodeMetricsConfig.txt](file:///Users/reginaldchapple/Developer/Fleet/CodeMetricsConfig.txt)).
3. `npm run lint` (`eslint` + `eslint-plugin-sonarjs` on JS/MJS, `stylelint` on CSS, `htmlhint` on static HTML).
4. `npm test` (`dotnet test Fleet.slnx --nologo` covering unit, architecture boundary, concurrency, and MVC/API integration tests).
5. `npm run verify:memory` (`./.agents/skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh --changed` — mandatory whenever `.cs`, `.csproj`, or native files change).
6. `docker compose config --quiet` (whenever `docker-compose.yml`, `Dockerfile`, or init scripts change) + `npm run audit:webhint` (when MVC views, headers, cookies, or `wwwroot` assets change).

### 5.2 Agent Skills Loading Rule (`.agents/skills/<skill-name>/SKILL.md`)

Before implementing or reviewing **any** slice below:
1. Read every skill listed in that slice's **Required Agent Skills** block from `.agents/skills/<skill-name>/SKILL.md`.
2. **Active Across Every Slice (Baseline Quality & Verification):**
   - `modern-csharp`, `analyzer-config`, `code-analysis`, `complexity`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
3. **Explicit Tooling Exclusions (per `AGENTS.md` & `quality-ci`):**
   - Do **not** introduce `csharpier`, `stylecop-analyzers`, `roslynator`, `fsharp`, or any Blazor/FluentUI packages.

---

## 6. Sequential Vertical Slice Plan

### Slice 1 — Infrastructure Alignment, Business Navi Permissions & Hierarchy Visibility Contract

**Goal:** Align Docker Compose (`postgres` + `redis` + `rustfs`) and `PermissionCodes` with Business Navi, expose hierarchy visibility (`Operator + Team Lead + ParentPosition`) and directory contracts from `Organization`, and scaffold `Fleet.Modules.Navi` (`navi` schema + Redis + RustFS wiring).

**Required Agent Skills (`.agents/skills/<name>/SKILL.md`):**
- **Architecture & .NET Stack:** `architecture`, `aspnet-core`, `entity-framework-core`, `modern-csharp`
- **Code Quality & Slice Gate:** `quality-ci`, `analyzer-config`, `code-analysis`, `complexity`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
- **Security & Containers:** `testing-for-broken-access-control`, `hardening-docker-containers-for-production`, `performing-container-image-hardening`

**Scope:**
- Update [docs/STACK.md](file:///Users/reginaldchapple/Developer/Fleet/docs/STACK.md) and retire [docs/CONCEPT.md](file:///Users/reginaldchapple/Developer/Fleet/docs/CONCEPT.md); clean up legacy `ruth_*` / multi-tenant SaaS env placeholders in [docker-compose.yml](file:///Users/reginaldchapple/Developer/Fleet/docker-compose.yml), [.env.example](file:///Users/reginaldchapple/Developer/Fleet/.env.example), and [02-init-rls-roles.sql](file:///Users/reginaldchapple/Developer/Fleet/deploy/init-scripts/02-init-rls-roles.sql) while preserving `postgres`, `redis`, `rustfs`, and hardened `fleet-host` (`read_only: true`, `user: 1654:1654`, `cap_drop: ALL`), granting `navi` schema privileges alongside `organization`.
- Replace `ops.*` in [PermissionCodes.cs](file:///Users/reginaldchapple/Developer/Fleet/src/Modules/Organization/Fleet.Modules.Organization.Contracts/PermissionCodes.cs) and `PermissionCatalog` with `navi.templates.org.manage`, `navi.templates.team.manage`, `navi.tasks.assign`, and `navi.runs.assign` (updating seeded permissions and existing `Fleet.Organization.Tests`).
- Extend `IOrganizationModule` (`Fleet.Modules.Organization.Contracts`) with:
  - `SearchActiveMembersAsync(string? query, CancellationToken)` returning `MemberDirectoryEntryDto` (`MemberId`, `DisplayName`, `PrimaryPosition`, `AssignedPositions`, `TeamIds`).
  - `GetVisibleOperatorMemberIdsAsync(Guid viewerMemberId, CancellationToken)` computing `{ viewer } ∪ { team members where viewer occupies IsTeamLead } ∪ { members occupying descendant Positions via ParentPositionId }` (plus `IsOrgAdmin` flag), backed by Redis `IDistributedCache` (`StackExchange.Redis` in prod/Docker, memory distributed cache fallback in SQLite tests) with deterministic cache invalidation on position/team-lead/member updates.
- Create `Fleet.Modules.Navi.Contracts`, `Fleet.Modules.Navi` (`internal sealed NaviDbContext` with `HasDefaultSchema("navi")` supporting Npgsql + SQLite, health checks for `navi_db`, `redis`, and `rustfs`), and `Fleet.Navi.Tests` in [Fleet.slnx](file:///Users/reginaldchapple/Developer/Fleet/Fleet.slnx).

**Acceptance Criteria:**
- Reflection boundary tests verify `Fleet.Modules.Navi.Contracts` has zero infrastructure/host refs and `Fleet.Modules.Navi` exports only `NaviModuleExtensions`.
- Multi-team / cross-team `ParentPosition` and `IsTeamLead` unit + integration tests verify exact `Operator + Team Lead + ParentPosition` visibility resolution and cache invalidation when seats or reporting lines change.
- `docker compose config --quiet` and `npm run check` exit `0`.

---

### Slice 2 — Opt-In Contact Graph (`Search -> Select -> Request -> Accept/Reject`) & Quick-Reach Aliases

**Goal:** Enable operators to build an opt-in colleague Contact List via org search and configure personal quick-reach aliases, powering deterministic recipient resolution across both Contact Aliases and canonical `Position + Full Name`.

**Required Agent Skills (`.agents/skills/<name>/SKILL.md`):**
- **Domain, Data & API:** `architecture`, `aspnet-core`, `dotnet-webapi`, `entity-framework-core`, `modern-csharp`
- **Code Quality & Slice Gate:** `analyzer-config`, `code-analysis`, `complexity`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
- **Security & Access Control:** `testing-for-broken-access-control`, `testing-api-for-broken-object-level-authorization`, `testing-api-for-mass-assignment-vulnerability`, `performing-csrf-attack-simulation`, `implementing-api-rate-limiting-and-throttling`, `exploiting-sql-injection-vulnerabilities`

**Scope:**
- **`navi` Entities & Configurations:**
  - `ContactRequest`: `Id`, `RequesterMemberId`, `TargetMemberId`, `Status` (`Pending`, `Accepted`, `Rejected`, `Cancelled`), `CreatedAtUtc`, `RespondedAtUtc` (filtered unique index preventing duplicate pending/accepted pairs; self-request guard).
  - `ContactAliasEntry`: `Id`, `OwnerMemberId`, `ContactMemberId`, `AliasesCsv` (`"marcus,marc"`), `NormalizedAliases` — enforcing per-owner alias uniqueness so one alias never maps to two contacts, and requiring an `Accepted` relationship.
- **`IRecipientResolver` (Redis-Cached):**
  - Resolves `<Target>` string by checking (1) caller's accepted Contact Aliases in Redis, then (2) exact normalized `<Position Name> <Member Full Name>` from `IOrganizationModule`, rejecting suspended/deactivated members (`IsActive == false`).
- **MVC & API Surface:**
  - `/Contacts` MVC controller/views (Org Member Search by name showing `Position + Full Name`, Outgoing/Incoming Requests with `Accept` / `Reject`, Accepted Contacts with inline Alias editor) + `/api/navi/contacts/*` JSON endpoints.

**Documented AI Boundary:**
- Records `UnmatchedRecipient` diagnostics when phonetic/typo variations of `Position + Full Name` fail exact normalization (see Section 4, Limit #3).

**Acceptance Criteria:**
- Integration tests covering full `Search -> Request -> Accept / Reject` state machine, BOLA checks (Member C cannot accept/reject a request between A and B, nor edit A's aliases), duplicate alias rejection, suspended-member exclusion, and deterministic resolution via both Contact Alias and `Position + Full Name`.
- `npm run check` exits `0`.

---

### Slice 3 — Deterministic Voice Spine: `PhraseMapper`, Prefix `UtteranceParser` & Redis Session Engine

**Goal:** Port and expand Navi's zero-AI C# voice engine into a multi-member, concurrency-safe command and repeat-back state machine with structured unmatched-utterance diagnostics.

**Required Agent Skills (`.agents/skills/<name>/SKILL.md`):**
- **State Machine & Maintainability:** `architecture`, `aspnet-core`, `dotnet-webapi`, `entity-framework-core`, `complexity`, `crap-score`, `modern-csharp`
- **Code Quality & Slice Gate:** `analyzer-config`, `code-analysis`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
- **Security & Concurrency:** `implementing-api-rate-limiting-and-throttling`, `exploiting-race-condition-vulnerabilities`, `testing-for-business-logic-vulnerabilities`

**Scope:**
- **Port & Extend Deterministic Parsers (`Fleet.Modules.Navi.Voice`):**
  - `PhraseMapper` (`CompleteItem`, `Confirm`, `Cancel`, `Repeat`, `Guidance`, `SkipItem`, `MarkPass`, `MarkFail`, `WalkThroughTasks`, `PauseListening` — zero allocations via `stackalloc` normalization).
  - `SpokenNumberParser` (cardinal/decimal/negative spoken numbers + unit-suffix stripping for `Number` & `Inventory` counts).
  - `AudioPayloadValidator` (`2 MiB` hard cap + magic-byte verification for `WebM`/`Matroska`, `WAV`, `Ogg`, `MP4` — never trusting `Content-Type`).
  - `UtteranceParser` (deterministic prefix grammar):
    - `Note: <body/>` | `Voice note: <body/>`
    - `Note for <recipient/>: <body/>` | `Voice note for <recipient/>: <body/>`
    - `Create task: <title/>` | `New task: <title/>`
    - `Create checklist <title/>: <step1/>, <step2/>, ...`
    - `Start <checklist title/>` | `Resume checklist`
    - Active-run contextual capture (`Number`, `YesNo`, `PassFail`, `Note: <step observation/>`, `Text`).
- **Multi-Member Session Partitioning (`IMemberVoiceSessionStore`):**
  - Keyed per `MemberId` (`org_member_id` claim) with per-member `SemaphoreSlim` turn gate and Redis-serialized session snapshot (`VoiceMode`, `PendingVoiceAction`, `ActiveRunVoiceSnapshot`, `LastSpokenReply`) so two simultaneous operators never cross-talk and container restarts preserve pending repeat-back state.
- **Unmatched Utterance Diagnostic Counter (`navi.unmatched_utterances`):**
  - Tracks unmatched deterministic turns by mode (`Idle` vs `InChecklistRun` vs `AwaitingConfirmation`) and failure class (`MissingPrefix`, `UnresolvedRecipient`, `UnparsedNumber`, `UnknownControl`) to empirically map AI needs.

**Acceptance Criteria:**
- Unit tests verifying `PhraseMapper` (including negative cases like *"I will complete the task tomorrow"* **not** triggering `"Task complete"`), `SpokenNumberParser`, `AudioPayloadValidator` magic-byte spoofing rejection, `UtteranceParser` prefix extraction, and concurrent multi-member `VoiceSessionEngine` isolation.
- Cyclomatic complexity and CRAP score checks clean on `VoiceSessionEngine` and `UtteranceParser`; `npm run check` exits `0`.

---

### Slice 4 — Async Member Notes (RustFS Voice Audio) & Permission-Gated Task Pool

**Goal:** Deliver end-to-end voice/text notes (with RustFS raw audio storage and one-way `Position + Full Name` / Alias delivery) and unassigned member task creation with permission-gated task assignment (`navi.tasks.assign`).

**Required Agent Skills (`.agents/skills/<name>/SKILL.md`):**
- **Application, Storage & API:** `architecture`, `aspnet-core`, `dotnet-webapi`, `entity-framework-core`, `modern-csharp`
- **Code Quality & Slice Gate:** `analyzer-config`, `code-analysis`, `complexity`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
- **Security & Storage Hardening:** `performing-directory-traversal-testing`, `testing-for-broken-access-control`, `testing-api-for-broken-object-level-authorization`, `testing-api-for-mass-assignment-vulnerability`, `testing-for-xss-vulnerabilities`, `performing-csrf-attack-simulation`, `testing-for-sensitive-data-exposure`

**Scope:**
- **Async Notes & RustFS Audio (`IAudioNoteStorage`):**
  - `RustFsAudioNoteStorage` (S3 HTTP PUT/GET/DELETE against `Storage:RustFs` with strict server-generated UUID object keys) + `ConfinedLocalAudioNoteStorage` (`Path.GetFullPath` root-prefix confinement) for local dev/tests.
  - Zero-loss staging: when an audio note turn arrives, raw validated audio is stored immediately as a staged object before `PendingVoiceAction` repeat-back (`"Note for Maintenance Lead Marcus Chen: '...' Confirm?"`); `"Yes"` commits `NaviNote`, while `"Cancel"` or superseded pending action deletes the staged audio object.
  - One-way recipient workflow: `GET /api/navi/notes/{id}/audio` streams audio strictly to `AuthorMemberId` or `RecipientMemberId` (`Cache-Control: no-store`, `X-Content-Type-Options: nosniff`). Recipients can **Acknowledge / Archive** (`AcknowledgedAtUtc`) or **Create Unassigned Task from Note** — zero reply/thread fields exist in the schema.
- **Unassigned Task Pool & Permission-Gated Assignment (`NaviTaskItem`):**
  - Any authenticated member creates **unassigned** tasks (`AssignedToMemberId = null`, `CreatedByMemberId = caller`, `TeamId = primaryTeamId`) via UI or voice (`"Create task: ..."` -> `"Yes"`). Attempted `AssignedToMemberId` payloads on creation by non-privileged callers are ignored/rejected (mass-assignment guard).
  - Endpoints/actions requiring `[Authorize(Policy = PermissionCodes.NaviTasksAssign)]` (satisfied by `navi.tasks.assign` or `org.admin`) assign or reassign tasks (`AssignedToMemberId`, `AssignedByMemberId`, `AssignedAtUtc`).
  - Operators view **"My Assigned Tasks"** and complete items via UI or idle `"Task complete"`.
- **MVC Views & JSON Endpoints:** `/Navi/Notes`, `/Navi/Tasks`, `/api/navi/voice/*`, `/api/navi/notes/*`, `/api/navi/tasks/*`.

**Acceptance Criteria:**
- Integration tests verifying:
  - Repeat-back `"Yes"` persists note + links recipient via Alias or `Position + Full Name`; `"Cancel"` purges staged audio.
  - Member C attempting `GET /api/navi/notes/{id}/audio` on a note from A to B receives `404`/`403` (BOLA check); path traversal keys are rejected.
  - Regular member can create unassigned tasks (`201`) but receives `403 Forbidden` when attempting to assign a task; member with `navi.tasks.assign` assigns task to Operator B, and Operator B completes it via `"Task complete"`.
- `npm run check` exits `0`.

---

### Slice 5 — CheckMate Templates (`Standard`, `Inspection`, `Safety`, `Inventory`) & Assignment Governance

**Goal:** Implement reusable templates across all four kinds (including **Inventory** par/unit definitions) and three scopes (`Organization`, `Team`, `Personal`), enforcing assigned execution on Org/Team templates and self-select/self-assign on Personal templates & On-Demand lists.

**Required Agent Skills (`.agents/skills/<name>/SKILL.md`):**
- **Domain & Persistence:** `architecture`, `aspnet-core`, `dotnet-webapi`, `entity-framework-core`, `modern-csharp`
- **Code Quality & Slice Gate:** `analyzer-config`, `code-analysis`, `complexity`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
- **Security & Business Logic:** `testing-for-broken-access-control`, `testing-api-for-broken-object-level-authorization`, `testing-api-for-mass-assignment-vulnerability`, `testing-for-business-logic-vulnerabilities`

**Scope:**
- **Domain & Schema (`navi.checklist_templates`, `navi.checklist_item_templates`, `navi.checklist_runs`, `navi.checklist_item_runs`):**
  - `ChecklistKind`: `Standard = 0`, `Inspection = 1`, `Safety = 2`, **`Inventory = 3`**.
  - `ChecklistScope`: `Organization = 0`, `Team = 1` (`TeamId` required), `Personal = 2` (`OwnerMemberId` required).
  - `ChecklistResponseType`: `Complete = 0`, `YesNo = 1`, `PassFail = 2`, `Number = 3`, `Text = 4`.
  - Inventory & numeric metadata on template items and snapshotted run items: `ItemCode` (optional SKU/bin label), `Unit` (e.g., `cases`, `gal`, `°F`), `ParTarget` (optional target stock), `MinValue` (reorder/low-bound threshold), `MaxValue` (capacity/high-bound threshold), `IsRequired`, `Prompt`, `Guidance`, `SortOrder`.
- **Template Authoring Authorization:**
  - `Scope.Organization`: requires `navi.templates.org.manage` (or `org.admin`).
  - `Scope.Team`: requires `navi.templates.team.manage` **and** active membership on `TeamId` (or `navi.templates.org.manage` / `org.admin`).
  - `Scope.Personal`: any active member (`OwnerMemberId == caller`), visible only to `OwnerMemberId`.
- **Run Creation & Assignment Rules:**
  - **Org-Wide & Team-Scoped Templates:** Instantiating a `ChecklistRun` requires `navi.runs.assign` (or `org.admin`, scoped to team for team-level assigners unless org-level) and an explicit `OperatorMemberId` target (`Status = Pending`, `AssignedByMemberId = caller`). Operators cannot self-assign `Organization` or `Team` templates.
  - **Personal Templates, Voice On-Demand Lists (`"Create checklist ..."`), and `"Walk me through my tasks"`:** Self-selected and self-assigned (`OperatorMemberId = caller`, `AssignedByMemberId = caller`) by the creator immediately.
- **Snapshot Immutability:** Instantiating a `ChecklistRun` deep-copies every item's `Prompt`, `Guidance`, `ItemCode`, `ResponseType`, `ParTarget`, `MinValue`, `MaxValue`, `Unit`, and `IsRequired` so subsequent template edits or archiving never mutate assigned or historical runs.

**Documented AI Boundary:**
- Voice-created personal lists (`"Create checklist ..."`) default steps to `ResponseType.Complete` unless edited in the template UI (see Section 4, Limit #4).

**Acceptance Criteria:**
- Authorization & business-logic tests proving:
  - Regular operator can create & self-run `Personal` templates and `"Walk me through my tasks"` bundles, but receives `403` trying to author `Organization`/`Team` templates or self-instantiate an unassigned `Organization` template.
  - Holder of `navi.runs.assign` dispatches an `Inventory` and `Safety` template run to an operator; editing the template afterward leaves the dispatched run's snapshot untouched.
- `npm run check` exits `0`.

---

### Slice 6 — Live `"Task complete"` Execution Engine, Inventory Variance & Hierarchy Reports

**Goal:** Power hands-free live execution of assigned and self-selected runs per operator, enforce `"Task complete"` and `Safety` skip guardrails, compute `Inventory` below-par/variance reports, and enforce `Operator + Team Lead + ParentPosition` report visibility.

**Required Agent Skills (`.agents/skills/<name>/SKILL.md`):**
- **Engine, Queries & Complexity:** `architecture`, `aspnet-core`, `dotnet-webapi`, `entity-framework-core`, `complexity`, `crap-score`, `modern-csharp`
- **Code Quality & Slice Gate:** `analyzer-config`, `code-analysis`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
- **Security, Concurrency & Logic:** `testing-for-business-logic-vulnerabilities`, `exploiting-race-condition-vulnerabilities`, `testing-for-broken-access-control`, `testing-api-for-broken-object-level-authorization`

**Scope:**
- **Per-Operator Live Run Execution (`ChecklistRunExecutionService`):**
  - Only `run.OperatorMemberId` can start, resume, record step inputs on, skip, or complete steps of a `ChecklistRun`. Starting a run demotes any other `InProgress` run owned by **that same operator** back to `Pending` without affecting any other operator's active run.
  - Spoken prompts & announcements (`ChecklistSpeechFormatter`): announces step number, `ItemCode` (for `Inventory`), `Prompt`, expected response type, `Unit`, and `ParTarget`/`MinValue` when applicable (*"Step 1 of 8: Whole Milk [SKU MILK-01]. Expecting a count in gallons, minimum par 6."*).
  - In-step actions (step remains open until `"Task complete"`):
    - `"Guidance"` -> speaks `step.Guidance`.
    - `"Repeat"` -> repeats current prompt and recorded value.
    - `"Pass"` / `"Fail"`, `"Yes"` / `"No"`, `SpokenNumberParser` numeric count/reading (immediately warning aloud if `< MinValue` below par or `> MaxValue`), `"Note: ..."` item observation, and `Text` capture.
    - Mid-run spin-off: `"Create task: ..."` (creates unassigned task linked via `SourceChecklistRunId`) or `"Note for <Contact/Position+Name>: ..."` (stages repeat-back -> `"Yes"` sends note linked via `LinkedChecklistItemRunId` and reminds: *"Saved. Still on Step 1..."*).
  - Sealing guards:
    - `"Task complete"` blocks when `IsRequired && !HasRecordedResponse` (*"Step 1 still needs a count in gallons before completing."*).
    - `"Skip item"` blocks when `run.Kind == ChecklistKind.Safety && step.IsRequired`.
    - Completing a step linked to an assigned `NaviTaskItem` (`LinkedTaskItemId`) automatically marks that `NaviTaskItem` completed.
- **Run Finalization & `Inventory` / `Inspection` Report Builder:**
  - Marks run `Flagged` if any item recorded `Fail` or breached `MinValue` / `MaxValue` (e.g., `Inventory` stock below par); otherwise `Completed`.
  - Generates structured Markdown `SummaryReport` (including a dedicated **Below-Par / Reorder Variances** table on `Inventory` runs showing `ItemCode`, `Prompt`, `Recorded`, `MinPar`, `ParTarget`, and `Delta`).
- **Hierarchical Read Enforcement (`Operator + Team Lead + ParentPosition`):**
  - All run detail, live progress, and report feeds (`/Navi/Runs`, `/Navi/Reports`, `/api/navi/runs/*`) filter and authorize strictly via `IOrganizationModule.GetVisibleOperatorMemberIdsAsync(viewerMemberId)`:
    - Operator sees their own runs.
    - Team Lead sees runs of all members on their led team(s) (and team-scoped runs of their team).
    - Ancestor `ParentPosition` holders see runs across their entire direct and transitive subordinate position tree (including cross-team subordinates).
    - Peer operators on the same or unrelated teams receive `404`/`403` when probing another operator's run ID.

**Acceptance Criteria:**
- Exhaustive state-machine & hierarchy integration tests verifying:
  - Normal speech/item notes never advance steps; only `"Task complete"` or allowed `"Skip item"` advances.
  - `Safety` required steps block skip; `Inventory` counts below `MinValue` warn aloud, mark the run `Flagged`, and populate the reorder variance section of `SummaryReport`.
  - Mid-run unassigned task & colleague note spin-offs return focus to the active step.
  - Visibility matrix test across 5 users (Operator, Peer on same team, Team Lead, Cross-Team `ParentPosition` Director, Unrelated Team Lead) proving exact `Operator + Team Lead + ParentPosition` access and `404` isolation for peers/unrelated leads.
- `npm run check` exits `0`.

---

### Slice 7 — Pure MVC Hands-Free Workspace, ES Module Audio Engine & Pocket UI

**Goal:** Deliver the complete browser experience inside `Fleet.Host` using pure ASP.NET Core MVC + framework-free ES modules (`navi-audio.js`, `navi-hud.js`) and a field-ready Glanceable Pocket UI, passing all static, runtime `webhint`, memory, and container hardening gates.

**Required Agent Skills (`.agents/skills/<name>/SKILL.md`):**
- **MVC Host & Frontend Ownership:** `aspnet-core`, `modern-csharp`, `biome`, `eslint`, `sonarjs`, `stylelint`, `htmlhint`, `webhint`
- **Code Quality & Slice Gate:** `quality-ci`, `analyzer-config`, `code-analysis`, `complexity`, `meziantou-analyzer`, `format`, `cpp-verification-and-static-analysis`
- **Production Security & Supply Chain:** `performing-security-headers-audit`, `performing-clickjacking-attack-test`, `performing-csrf-attack-simulation`, `testing-for-xss-vulnerabilities`, `testing-cors-misconfiguration`, `testing-for-host-header-injection`, `testing-for-open-redirect-vulnerabilities`, `hardening-docker-containers-for-production`, `performing-container-image-hardening`, `scanning-containers-with-trivy-in-cicd`, `generating-and-analyzing-sboms`, `implementing-secrets-scanning-in-ci-cd`

**Scope:**
- **MVC Navigation & Views (`src/Fleet.Host`):**
  - Update [_Layout.cshtml](file:///Users/reginaldchapple/Developer/Fleet/src/Fleet.Host/Views/Shared/_Layout.cshtml) with top-level navigation (**Workspace / Runs**, **Templates**, **Tasks**, **Notes**, **Contacts**, **Reports**, **Organization**) and permission-aware badges/actions.
  - Build clean, semantic, accessible Razor views (`.cshtml` — zero inline styles, explicit `button type="button|submit"`, ARIA live regions for spoken replies and `Flagged` badges) styled via `wwwroot/css/site.css` & `wwwroot/css/navi.css`.
- **Framework-Free Client Voice Engine (`wwwroot/js/navi-audio.js` + `wwwroot/js/navi-hud.js`):**
  - Port RMS VAD (`0.022` default threshold, `900ms` silence cutoff), Push-to-Talk, hard `350ms` post-TTS echo-gate (`window.speechSynthesis`), `WakeLock` re-acquisition on visibility restore, and `MediaSession` earbud controls (`play`/`pause` toggle VAD, `nexttrack` -> `"Yes"` when confirming else `"Task complete"`, `previoustrack` -> `"Repeat"`).
  - Wire browser `SpeechRecognition` (with clean fallback banner when unsupported) + `MediaRecorder` upload (`X-CSRF-TOKEN` antiforgery header + `fetch`) against `/api/navi/voice/*`, updating the DOM HUD without Blazor or page reloads.
- **Glanceable Pocket Run Overlay:**
  - Full-viewport high-contrast dark overlay toggled from the Voice HUD: huge step counter (`3 / 12`), `Kind` badge (`INVENTORY` / `SAFETY`), `ItemCode` & `Unit`/`MinValue` par hint, `Confirm?` repeat-back strip, quick phrase buttons (`PASS`, `FAIL`, `TASK COMPLETE`, `GUIDANCE`), and a giant lower-half thumb Push-to-Talk + VAD mute bar.
- **End-to-End Stack & Audit Verification:**
  - Extend [audit-webhint.mjs](file:///Users/reginaldchapple/Developer/Fleet/scripts/audit-webhint.mjs) to audit both auth/org routes and authenticated `/Navi` workspace views for accessibility, button types, viewport/charset, no-inline-styles, security headers, and `Set-Cookie` hygiene.

**Acceptance Criteria:**
- End-to-end integration + live stack verification (`docker compose --profile app up -d --build`):
  1. Bootstrap Admin sets up Org, creates `Operations` team, `Team Lead` seat (`navi.templates.team.manage`, `navi.tasks.assign`, `navi.runs.assign`), `Operations Director` parent seat, and `Line Operator` seat.
  2. Operator & Team Lead connect via `Search -> Request -> Accept` and set quick Contact Alias; Operator sends voice note via alias (stored in RustFS) and creates an unassigned task.
  3. Team Lead assigns the task and dispatches an `Inventory` template run to Operator; Operator runs it hands-free via Pocket UI, logs a below-par count, seals steps with `"Task complete"`, and produces a `Flagged` Inventory Report visible to Operator, Team Lead, and Operations Director (and hidden from unrelated peers).
- `npm run check` (`biome`, `dotnet format`, `eslint`/`sonarjs`, `stylelint`, `htmlhint`, `dotnet test Fleet.slnx`, `check_slice_memory.sh --changed`) and `npm run audit:webhint` all exit `0`.
