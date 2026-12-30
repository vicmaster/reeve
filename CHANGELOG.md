# Changelog

All notable changes are recorded here. This project follows [Semantic
Versioning](https://semver.org), with one rule specific to what it does — see
[Versioning policy](#versioning-policy).

## [0.11.0] - 2026-12-30

Reeve supports ActionMCP up to 0.205, and tries again when MySQL deadlocks while a new ledger
starts. No audit-entry contract change: it stays `4`.

### Upgrading from 0.10.0

`bundle update reeve`. There is no migration and nothing to configure.

### Changed

- The ActionMCP adapter supports `actionmcp` 0.200 to 0.205, up from 0.203. ActionMCP 0.300
  is still refused: it changes how `request_input!` pauses a tool.

### Fixed

- The README said ActionMCP background tasks have no user and are refused `no_principal`.
  From ActionMCP 0.203 the job carries the signed-in user, so those calls are authorized and
  recorded as that user. Reeve's behavior is unchanged.
- On MySQL, several writers starting a new ledger at the same moment could deadlock, and one
  call failed. That writer now tries again. Inside a transaction your application opened, the
  error still reaches you, because MySQL has rolled your transaction back too.

## [0.10.0] - 2026-11-11

Reeve now rides the official MCP SDK (`require "reeve/mcp"`) and ActionMCP
(`require "reeve/action_mcp"`). No audit-entry contract change: it stays `4`.

### Upgrading from 0.9.0

`bundle update reeve`. Nothing changes unless you require the new adapter. If you do, read
the next paragraph first.

**Requiring `reeve/mcp` or `reeve/action_mcp` under the default `:deny` refuses every tool
of that library that has no `guard_with`, on its next call, including SDK tools registered
with `server.define_tool`.** That is deny-by-default working as documented. Set
`config.unguarded_tools = :allow_with_warning` while you add guards, then switch back.

### Added

- **Official MCP SDK adapter**, `require "reeve/mcp"`, for `mcp` 1.x (verified on 1.0.0 and
  1.9.0), on Ruby 3.0+. Every SDK tool class, block tools included, goes through the
  envelope. `guard_with`, `redact`, `scoped` and `authorize!` are class methods on every
  tool. A denial reaches the client as a tool error naming the rule.
- **ActionMCP adapter**, `require "reeve/action_mcp"`, for `actionmcp` 0.200 to 0.203
  (Rails 8.1, Ruby 3.2+). The envelope runs inside ActionMCP's error handling, so tool errors
  and denials are recorded before ActionMCP replaces them, and what a tool renders is held
  until the call is allowed. The principal is `ActionMCP::Current.user` through your
  resolver; background-task calls have no user and are refused `no_principal` unless your
  resolver finds one. The adapter reaches into ActionMCP's internals, so it refuses to load
  on a version it was not verified against.
- **`guard_with` plus `scoped` on both.** These tools return a finished response or render
  content, not records, so Reeve allows or refuses the output whole; it does not narrow it.
  The output is allowed only if the tool read through `scoped(...)` during the call. That
  check is one flag per call: a tool that calls `scoped(Invoice)` and also renders
  `Invoice.find(id)` passes. Fetch any other record through `authorize!`.
- **`request:` on `Reeve.invoke` and `Inventory#dispatch`**, read by the principal resolver
  as `context.request` and never recorded. For what identifies the human (a server context,
  a verified token, a session) and must not land in the ledger. `metadata:` keeps its
  meaning: recorded and redacted.
- The testing kit runs SDK and ActionMCP tool classes with no `invoke:`, one ledger row per
  call. A tool class can say how it is run by defining `reeve_run(arguments)`; the adapters
  do.

### Fixed

- The fast-mcp adapter opened a second envelope when the call was already inside one (the
  testing kit's default invoker, or a host that wraps `Reeve.invoke` around a fast-mcp
  call). The second one had no principal, so the call was refused and recorded twice. It now
  runs inside the envelope that is already open.

### Known limitations

- fast-mcp and the official SDK cannot share a process. fast-mcp ships `lib/mcp/tool.rb`
  and `lib/mcp/server.rb`, the paths the SDK loads `MCP::Tool` and `MCP::Server` from, so
  loading fast-mcp first hides the SDK's classes. `reeve/mcp` refuses to load in that case
  and says why.
- Every SDK block tool is a new class, and Reeve keeps every tool class it sees. A server
  built per request that calls `define_tool` grows that list on every request; define block
  tools once at boot with `MCP::Tool.define` and pass them in `tools:`.

## [0.9.0] - 2026-11-09

The compliance suite can now prove the ledger anchor works, with no test of your own. No
audit-entry contract change: it stays `4`.

### Upgrading from 0.8.0

`bundle update reeve`. No migration, and nothing changes unless you turn the new setting on.

### Added

- `config.compliance_anchored`: when `true`, the compliance suite's `LedgerChain` check also
  proves the ledger anchor round-trips, as `LedgerChain.new(anchored: true)` does on its own.
  Off by default, so a suite never publishes to an anchor it was not told to use.

## [0.8.0] - 2026-10-25

Two additions to the tamper-evident ledger: **anchoring**, checkpoints of the chain kept
outside the database, so deleting the newest entries or the whole ledger is caught; and
**retention**, purging the oldest entries up to a checkpoint without breaking verification.
No audit-entry contract change: it stays `4`.

### Upgrading from 0.7.0

1. `bundle update reeve`, then `bin/rails generate reeve:upgrade && bin/rails db:migrate`. It
   adds one table, `reeve_audit_retentions`; nothing in the ledger table changes.
2. Grant the application's database role `SELECT` on `reeve_audit_retentions`.
3. If anything reads the text output of `bin/rails reeve:verify_ledger`, switch it to
   `FORMAT=json`: every summary line now ends with its anchoring (`; not anchored` until you
   set one up). Existing JSON keys are unchanged.

Anchoring and retention are both opt-in; the README shows how to set each up.

### Anchoring

The chain's own records live in the same database as the entries, so two kinds of tampering
went unseen: deleting the newest entries and rewinding the head to match, and deleting the
whole ledger, which read as "no chain". A new epoch nobody had written under yet could also
be deleted without trace. Now reeve can make a **checkpoint**, one signed line saying how far
the chain reached, and hand it to an **anchor**: storage you choose, outside the database.
Verification checks the ledger against every checkpoint.

**No contract change.** The audit-entry contract stays `4`. Nothing changes for a ledger
write. (Retention, below, adds one table.)

#### Added

- `bin/rails reeve:checkpoint_ledger` (`Reeve::Tasks.checkpoint_ledger`,
  `Reeve::Audit::Chain.checkpoint!`): makes a checkpoint, publishes it, and prints it. Exit `0`
  made, `1` refused (no key, no chain yet) or the anchor failed; the line is printed either way
  so it can be stored by hand.
- `config.ledger_anchor`: any object with `publish(line)` and `checkpoints`. reeve ships
  `Reeve::Audit::FileAnchor`, a file it only ever appends to. It is a building block: on the
  database host it protects nothing. Point it at storage the database's users cannot change,
  such as a mount backed by an object-locked bucket, and use one per environment.
- `reeve:verify_ledger` checks against the anchor's checkpoints when one is configured.
  `CHECKPOINTS=path` reads a file of checkpoint lines instead, `CHECKPOINTS=` (empty) uses
  none, and `FROM=latest` walks only what came after the newest checkpoint. A checkpoint line
  that does not read is exit `2`, naming its position.
- New breaks, all exit `1`: `checkpoint_not_reached`, `checkpoint_mismatch`,
  `checkpoint_altered`. A checkpoint signed by a key not configured is unverifiable (exit `2`).
  With a checkpoint, an emptied ledger is BROKEN, not NO CHAIN.
- `reeve:rotate_ledger_key` makes a checkpoint after opening an epoch when an anchor is
  configured, so the new epoch is pinned before anything is written under it.
- `Reeve::Checks::LedgerChain.new(anchored: true)`: also makes a checkpoint, reads it back
  from the anchor and verifies against it. Run it as a test of its own (the README shows how);
  the suite's own `LedgerChain` never reads the anchor, since checkpoints earlier runs left
  name test databases that are gone.

#### Changed

- **Every summary line that follows a walk now ends with its anchoring**: `; not anchored`,
  or `; anchored at #48,000 (checkpoint 2026-10-25 14:00 UTC), 211 entries after it`. This
  applies whether or not you configure an anchor. If something reads the text report, read
  `FORMAT=json` instead; its existing keys are unchanged, and it gains `checkpoints`,
  `anchored_at`, `beyond_anchor`, `walked_from` and `breaks[].checkpoint`.

#### Limits, stated plainly

- Entries written after the latest checkpoint can still be removed without trace. The summary
  line counts the entries still there after it, not ones deleted; how often you checkpoint is
  the size of that window.
- A checkpoint is only as safe as its store. One an attacker can delete or overwrite protects
  nothing, and reeve cannot make a store append-only.
- A leaked key can still rewrite the chain from any point, but not a checkpoint made before
  the leak: rewriting an entry it saw changes the digest it names.
- Restoring a backup older than a checkpoint reads as BROKEN, because the restored ledger lost
  entries that checkpoint saw. A database reset on purpose needs a new anchor file.
- A checkpoint's time is the producing host's clock, for people. Verification never uses it.

### Retention

The ledger could only grow, and deleting old rows by hand broke the chain and read as
tampering. Now `bin/rails reeve:purge_ledger` removes the oldest entries up to a checkpoint
your anchor holds, writes an archive of them first, and leaves a signed **retention record**, so
the rest still verifies and the purge reads as a purge.

**One migration, no contract change.** `bin/rails generate reeve:upgrade` adds the table
`reeve_audit_retentions`; the audit-entry contract stays `4`. Grant the application's role
`SELECT` on it. Nothing is purged until you run the task.

**The constitution's append-only rule now has one exception** (1.1.0): application code still
cannot update or delete an entry; only this operator-run purge can, and only behind a verified,
anchored checkpoint, on a database role the application does not use, after writing a signed
record.

- `config.ledger_retention_connection`: an abstract ActiveRecord class connected to the ledger's
  database as a role with `DELETE`; the purge refuses another database, or the application's
  own user (SQLite has no roles, so there it warns).
- `bin/rails reeve:purge_ledger`: `OLDER_THAN=365d` or `THROUGH=sequence`; exactly one of
  `ARCHIVE=path` (a new file each run) and `NO_ARCHIVE=1`; nothing removed without `CONFIRM=1`.
  Exit `0` for a dry run, a purge, or nothing to purge (the first line says which); `1` refused,
  with the reason and the fix. It requires the whole ledger to verify INTACT first. A purge
  stopped midway leaves rows "awaiting purge" (INTACT, not a break); any rerun finishes it first.
  The README shows the role, the grants and the `database.yml` entry.
- `bin/rails reeve:verify_archive ARCHIVE=path`: verifies an archive on its own, from its start to
  its boundary checkpoint. It needs the application (for the table's column types), not the
  purged rows.
- Verification starts after the latest purge, names the purged range on every summary line,
  reports checkpoints older than it as purged, and gains `retention_altered` (BROKEN) and the JSON
  keys `retention` and `awaiting_purge`.

Keep every ledger key: epoch and retention records stay in the ledger and are checked under
their own keys, and archives need the keys of the rows they hold.

Limits, in plain words: what a purge removed without an archive is gone for good, and the record
proves only that it existed and verified. An archive is a file you must keep safe, as you do the
anchor. A row edited inside the purged range while the purge runs is not reported by the ledger,
because it is being removed; the archive holds what was read.

## [0.7.0] - 2026-10-23

0.6.0 let a ledger be verified across a key rotation, provided the old key was kept as a
retired key. It did not record the rotation itself: nothing in the ledger said which key had
signed which stretch of it. So an entry whose key id was rewritten to a fingerprint nobody
holds read as "signed by a key you don't have" (exit 2), not as tampering, and an operator
who replaced the key without keeping the old one learned it only when verification later
came back unverifiable. Now every key that signs the ledger opens a numbered **key epoch**,
every new entry records its epoch inside its digest, and `bin/rails reeve:rotate_ledger_key`
performs and checks a rotation.

**Audit-entry contract `3` → `4`, and a migration is required.** One nullable column,
`chain_epoch`, and one new table, `reeve_audit_chain_epochs`. The bump is MAJOR by the
contract's own rule, for two reasons: `chain_digest` on a contract-4 entry covers the epoch,
which a contract-3 digest does not, and a NULL epoch means "chained before key epochs" on a
contract-3 entry where a chained contract-4 entry always has one. The rule's wording now
states that exception instead of leaving it to precedent.

### Upgrading from 0.6.0

1. Update the gem, then generate and run the migration. Nothing in your initializer changes.

   ```bash
   bundle update reeve
   bin/rails generate reeve:upgrade
   bin/rails db:migrate
   ```

   Migrate before the new code serves traffic: until the table is migrated, every chained
   write fails with a `Reeve::ConfigurationError` naming `reeve:upgrade`, so guarded calls fail
   closed. (`bin/rails reeve:verify_ledger` keeps working on an unmigrated table and checks it
   as 0.6.0 did.)

2. Grant the application's database role `INSERT` and `SELECT` on the new table — never
   `UPDATE`:

   ```sql
   GRANT INSERT, SELECT ON reeve_audit_chain_epochs TO app_role;
   ```

3. Deploy. The first chained write after the migration — normally the first guarded tool
   call — opens epoch 0 with your configured `ledger_key`. Until then, verification shows no
   epochs. Entries already in the ledger are not touched; verification lists them as "before
   epoch 0" and checks them exactly as 0.6.0 did.

Servers still running 0.6.0 during the deploy keep writing contract-3 entries. They are never
reported as tampering: they verify wherever their key is configured, and are unverifiable
where it is not, exactly as in 0.6.0.

### Rotating the ledger key

Do these in order. The old key stays configured throughout: it is what verifies the
entries it signed, for as long as you keep it.

1. Configure the new key as `ledger_key` and move the old one to `retired_ledger_keys`.
   Assign `ledger_key` first — a key may not be both the signing key and a retired one,
   even for the moment between the two lines:

   ```ruby
   config.ledger_key = Rails.application.credentials.reeve_ledger_key_2026
   config.retired_ledger_keys = [Rails.application.credentials.reeve_ledger_key_2025]
   ```

   If your `ledger_key` is the one the generated initializer derives from
   `secret_key_base`, rotating `secret_key_base` is this step, and the old derived key must be
   captured *before* you change `secret_key_base`, while the app can still derive it:

   ```bash
   bin/rails runner 'puts [Rails.application.key_generator.generate_key("reeve audit ledger", 32)].pack("m0")'
   ```

   Store the printed value in credentials (say as `reeve_ledger_key_previous`), rotate
   `secret_key_base`, and keep the derived line as it is:

   ```ruby
   config.ledger_key = Rails.application.key_generator.generate_key("reeve audit ledger", 32)
   config.retired_ledger_keys = [Rails.application.credentials.reeve_ledger_key_previous.unpack1("m0")]
   ```

2. Deploy everywhere. From the first write a server makes with the new key, that key opens
   the next epoch. Servers still on the old key during the deploy keep writing under the old
   epoch; those entries verify. No write fails because a rotation is under way.

3. Run the rotation task once the deploy has finished, on a host configured like your
   servers (both keys):

   ```bash
   bin/rails reeve:rotate_ledger_key
   ```

   It prints one of three first lines and exits accordingly:

   | First line | Exit | Meaning |
   |---|---|---|
   | `reeve ledger key: ROTATED — epoch N opened with key …` | 0 | The task opened the new epoch, starting one past the newest entry. |
   | `reeve ledger key: CURRENT — epoch N already signs with the configured key …` | 0 | A write already opened it — the usual result on a ledger that was written to during the deploy — or you ran the task twice. Nothing written. |
   | `reeve ledger key: REFUSED — …; nothing was written` | 1 | See below. Nothing written. |

   It refuses when no `ledger_key` is configured; when the configured key already opened an
   earlier epoch (a key opens one epoch, ever — configure a new one); and when the current
   epoch's key is not configured on the host running the task, because that epoch's entries
   would become unverifiable there. The last refusal names the fix: add the old key to
   `retired_ledger_keys`. Only if that key is truly lost, run
   `ACCEPT_UNVERIFIABLE=1 bin/rails reeve:rotate_ledger_key`: it reports ROTATED (exit 0) and
   adds a line starting `warning: ` saying the earlier epoch is unverifiable on this host. The
   same `warning: ` line on a CURRENT result means the same thing about the previous epoch.

   Keys are never printed, only their 16-character fingerprints. The same result is
   available from Ruby as a value: `Reeve::Audit::Chain.rotate_key!` returns a `Rotation`
   with `status`, `reason`, `epoch`, `key_id`, `first_sequence`, `previous_epoch`,
   `previous_key_id` and `warnings`.

4. Verify:

   ```bash
   bin/rails reeve:verify_ledger
   ```

   With both keys configured it reports INTACT and, under the summary, one line per epoch
   with its key fingerprint, the sequence it begins at, how many entries named it, and
   `verified`. An epoch whose key is not configured where you run it is listed as
   `key not configured`, and the run is UNVERIFIABLE (exit 2) — never INTACT.

5. Keep the old key in `retired_ledger_keys` for as long as the entries it signed must
   verify — in practice, for the life of the ledger. Removing it makes every run on that host
   UNVERIFIABLE (exit 2) from then on; nothing re-signs those entries under a new key.

Behaviour changes worth reading before upgrading:

- **Entries name their epoch.** Every chained entry written at contract 4 records
  `chain_epoch`. Query by it: `Reeve::Audit::Entry.where(contract_version: 4, chain_epoch: 1)`
  (on a contract-3 entry the column is outside the digest and means nothing).
- **A rewritten key id or epoch is now tampering.** An entry whose `chain_key_id` or
  `chain_epoch` no longer matches the epoch records, and an entry that names an epoch with no
  record, are reported as BROKEN (exit 1), with the new break kinds `epoch_mismatch` and
  `epoch_missing`. In 0.6.0 the first of these was UNVERIFIABLE. An epoch record that was
  edited or renumbered is BROKEN too (`epoch_altered`); so is one deleted while entries name
  it. An epoch record forged under a key the verifier does not hold reads as UNVERIFIABLE —
  never INTACT — and deleting the newest epoch before anything was written under it is not
  detected.
- **Entries without an epoch are unchanged.** Entries chained before epoch 0, and contract-3
  entries written by 0.6.0 servers during the deploy, are checked exactly as in 0.6.0: a
  rewritten key id on one of them still reads as unverifiable. The ledger has no record of
  which keys signed them, and reeve does not invent one after the fact.
- **Two rotations with no write between them** open two epochs that begin at the same
  sequence; the first never signs anything. Not a break.
- **The unverifiable count includes epoch records.** `unverifiable_count` (and the JSON
  `totals`) count an epoch record whose key is not configured, as they already counted the
  genesis.
- **JSON output** gains `epochs` — an array of `{ "epoch", "key_id", "first_sequence",
  "entries", "status" }`, `status` one of `verified`, `key_not_configured`, `altered` — and
  `before_first_epoch`, the integer count of entries chained before epoch 0 (null, like
  `head_at_start`, when nothing was walked). Each break gains `epoch`. Every existing field is unchanged.
  The text report is unchanged for a ledger with one verified epoch and nothing before it.
- **Custom recorders** that call `Reeve::Audit::Chain#append!` need no change: rows at
  contract 4 are stamped with their epoch; rows passed at contract 3 are chained as before,
  without one.
- **A ledger on its own database**: connect `Reeve::Audit::ChainEpoch` the same way as
  `Reeve::Audit::ChainRecord` (for example with the same `connects_to`). Verification refuses,
  naming the model, if either reads from another database.

What this adds to the guarantee, and what it does not, is in the README under
"Tamper-evident, within stated limits". In short: a key the verifier does not hold still
cannot be checked — epochs make that loss visible and attribute it to a named epoch, they do
not undo it — and a leaked key, retired or current, can still rewrite what it signed.

### Added

- `bin/rails reeve:rotate_ledger_key` and `Reeve::Audit::Chain.rotate_key!`.
- Key epochs: `reeve_audit_chain_epochs`, `chain_epoch`, and their verification.
- The `reeve:upgrade` step to contract 4.

## [0.6.0] - 2026-10-10

The ledger has been append-only at the library level since 0.1.0: no API updates or deletes
an entry, and the generated migration documents the grant that enforces the rest. Nothing
*detected* a change made outside the library. A DBA, a stolen application credential or a
well-meant data fix could edit, delete or reorder rows, and the ledger read exactly as
before. Now every row is chained to the one before it with a keyed digest, and
`bin/rails reeve:verify_ledger` reports every place the chain no longer holds.

**Audit-entry contract `2` → `3`, and a migration is required.** The new columns are
nullable, so the shape change is additive; the bump is MAJOR by the contract's own rule,
because what an absence means changed. On a contract 1–2 row a NULL digest means "written
before chaining"; on a contract-3 row it means the row was written unchained, which
verification reports. Upgrading is three steps:

```bash
bin/rails generate reeve:upgrade
bin/rails db:migrate
```

then add the line the generator prints to `config/initializers/reeve.rb`:

```ruby
config.ledger_key = Rails.application.key_generator.generate_key("reeve audit ledger", 32)
```

Existing rows are not touched. They are reported as "not covered" from then on, and are
exactly as trustworthy as they were before.

What this detects and what it does not are set out in the README, under "Tamper-evident,
within stated limits". In short, it does **not** detect a change made by someone holding
the key; the newest rows deleted by someone who also rewinds the chain record's head; the
whole ledger deleted (reported as *no chain*, never as a pass); or anything about rows
written before the upgrade. It detects; it does not prevent.

Behaviour changes worth reading before upgrading:

- **A ledger key is required.** Without one, every guarded call fails with
  `Reeve::AuditWriteError` (cause `Reeve::LedgerKeyError`, naming the setting). Under
  `audit_failure_mode = :warn` the call goes through and the row is written *unchained*, a
  warning is logged on every such write, and verification reports the row.
- **Rotating `secret_key_base` rotates the ledger key**, if you keep the generated line. Put
  the old derived key in `config.retired_ledger_keys`, or entries it signed become
  unverifiable — reported as such, never as tampered. A dedicated key avoids the coupling.
- **Writes serialize on the chain record.** About 0.5 ms more per ledger write on SQLite and
  about 1 ms on PostgreSQL. Under the default recorder inside a transaction the host opened,
  the lock is held until that transaction ends; `IsolatedRecorder` holds it for one insert.
- **Rails 7.0 with SQLite:** sqlite3 1.x waits for the write lock while holding Ruby's GVL,
  so concurrent guarded calls in one process can fail closed after the busy timeout. Rails
  7.1+ or a server database avoids it. The limit predates this release; the chain's longer
  write makes it likelier.
- **The compliance suites run one more check, `LedgerChain`.** It writes an entry of its own
  and fails without a key, on a broken or unverifiable chain, or on unchained entries. It is
  skipped, saying so, when there is no compliance tool to write with or no ledger loaded.
  The test environment needs the key line too; the generated one works there unchanged.
- **Breaking for custom recorders** that write to `Reeve::Audit::Entry`: rows must be written
  through `Reeve::Audit::Chain#append!` (or `#append_unchained!` to keep running without a
  key), or verification reports them as unchained.
- **A table still at contract 2** now fails with `Reeve::ConfigurationError` naming
  `reeve:upgrade`, instead of a column error from inside the write.
- **Known limit, MySQL:** a number in a tool's arguments beyond double precision is stored
  rounded by MySQL's `JSON` type, and its row then fails to verify. A false alarm, never a
  false pass.
- **During a rolling deploy**, servers still on 0.5.0 keep writing contract-2 rows. They
  are counted as not covered, not reported as tampering.

### Added

- **The ledger chain** (`Reeve::Audit::Chain`). Every entry carries a sequence number, the
  16-character fingerprint of the key that signed it, and an HMAC-SHA256 digest over its
  canonical form and its predecessor's digest. The digest is computed over the values the
  database stores — defaults, casts and JSON normalization included — so a row verifies
  after a dump and restore with every primary key renumbered.
- **`Reeve::Audit::Chain.verify`** (optionally with `keys:`, for an auditor's own copy of the
  key) and **`bin/rails reeve:verify_ledger`**, registered by a Railtie that loads only when
  Rails is present. Exit status `0` intact, `1` broken, `2` could not verify; `LIMIT=` caps
  the breaks listed, never the totals; `FORMAT=json` writes every break. Every line that
  says *intact* or *pass* states the covered range and the uncovered count beside it.
  `Reeve::Tasks.verify_ledger` is the same check without Rake.
- **`config.ledger_key`** and **`config.retired_ledger_keys`**, validated at assignment (32
  bytes minimum) and shown only as fingerprints in `to_h`, `inspect`, logs and reports.
- **`Checks::LedgerChain`**, in both compliance suites.
- **`reeve:upgrade`**'s contract-3 step, which prints the initializer line, the rotation
  warning and how to build the new index concurrently on a large PostgreSQL ledger. A step
  now counts as applied only when its columns and its tables both exist.

### Fixed

- **A per-tool compliance check with no tools to check is skipped, not passed.** With no
  tool registered, `compliance_tools` set to `[]`, or `tools: []`, `Reeve::Checks.run`
  returned an empty `Report` — which reads as passed — so the RSpec shared group and
  `ComplianceAssertions` showed all six per-tool checks green over zero tools. Each now
  returns one skipped result, "no compliance tools to check, so GuardDeclared established
  nothing — the registry is empty and no endpoint inventory routes a tool" (or `the run was
  given tools: []`, or `compliance_tools is []`), shown as pending in RSpec and as a skip
  in Minitest. Over an empty registry `run_all` used to report only the ledger-wide checks
  (two in 0.5.0); it now also reports the six per-tool skips. Nothing that ran over at
  least one tool changes.
- **The framework-free gate fails when a check had nothing to check.** The README's
  `abort report.to_s unless report.passed?` stayed green over zero tools, because a skip is
  not a failure. The documented gate is now
  `abort report.to_s if report.failed? || report.nothing_checked?`, using the new
  `Report#nothing_checked?`. A skip for a missing inventory does not trip it.


## [0.5.0] - 2026-10-01

Reeve protects the tools routed through it, and only those. A server that registers its
tools as names and handler blocks can send some through `Reeve.invoke` and run the rest
directly — and the direct ones are not unguarded, they are invisible: no denial, no scope,
no ledger row, and nothing that says so. The compliance suite could not see them either,
because it walks tools reeve was told about. A green run certified the subset reeve
happened to know, and read exactly like a green run over the whole endpoint.

**The audit-entry contract is unchanged at `2`, so no migration is required.** One new
`rule` value, `unbound_tool`, can appear — only for a host that dispatches through an
inventory.

Behaviour changes worth reading before upgrading:

- Both compliance suites have one more check, `EndpointCoverage`. Until `config.inventory`
  is set it is **skipped** — pending in RSpec, a skip in Minitest — with a message saying
  the endpoint was not verified. Nothing that passed before fails.
- A `Report` now counts and prints skipped results (`8 checks, 7 passed, 0 failed, 1
  skipped`, followed by `SKIP EndpointCoverage` and its reason). `passed?` is unchanged: a
  skip is not a failure.
- A multi-line check message is now indented as one block under its `FAIL` heading.

**On Rails 7.0, keep `json` below 3.0.** json 3.0 dropped the `quirks_mode:` keyword that
ActiveSupport 7.0 still passes to `JSON.generate`, so the ledger cannot serialize a row.
Under the default `audit_failure_mode = :fail`, reeve fails closed: every invocation raises
`Reeve::AuditWriteError` rather than running unrecorded — nothing goes unaudited, and
nothing runs. Under `:warn`, every call runs and none is recorded. The defect is ActiveSupport's, not
reeve's, and no reeve version works around it; pin `gem "json", "< 3"` until the
application is on a Rails that supports json 3. Reeve's own CI pins it on the Ruby 3.0
job for the same reason.

### Added

- **`Reeve::Inventory`** — the host's registered tool names, which of them route through
  reeve and to which class, and which are exempt and why. Every part takes a value or a
  callable, so a Rails initializer can declare it without autoloading application
  constants. No MCP library involved: a list of names is the whole protocol.

  - `#report` classifies every registered name as protected and guarded, routed but
    unguarded, bypassing reeve, or exempted — plus anything the inventory names that the
    server does not register, which is usually a rename that left the real name unbound.
    The output names tools, classes and exemption reasons, never an argument, a principal
    or a record, so it is safe in a CI log.
  - `#verify!` raises `Reeve::IncompleteInventoryError`, carrying the report, unless every
    registered name is guarded or exempt. For boot, a deploy step, or CI.
  - `#dispatch(name, ...) { handler }` is the dispatch boundary. A routed name runs through
    `Reeve.invoke`, with the handler block as the body; an exempt name runs as written; any
    other name is treated as a tool with no guard — refused with the new `unbound_tool`
    rule under `unguarded_tools = :deny`, or run unscoped with `guard: "none"` under
    `:allow_with_warning` — and recorded either way. A host that dispatches through it
    cannot have a tool that bypasses reeve.
  - An exemption needs a non-empty reason, and is listed in every report, complete or not.

- **`config.inventory`**, and **`Checks::EndpointCoverage`**, which compares a compliance
  run against it. Passes only when the inventory is complete and the run covered all of
  it; fails when the run claimed the whole endpoint and a registered tool bypasses reeve
  or reaches it unguarded; skipped when no inventory is declared, or when
  `compliance_tools` or `tools:` narrowed the run, naming what was left out. The
  incremental path stays open, and a subset can no longer pass for the endpoint.

- **Skipped results.** `Testing::Result.skipped`, `Result#skipped?`, `Report#skips` and
  `Report#skipped?`. Only `EndpointCoverage` produces one.

### Changed

- The compliance suites' default population includes every class the inventory routes to.
  A registry of blocks has no reason to `include Reeve::Guard` anywhere, so a routed class
  with no guard would otherwise never reach `GuardDeclared`.

## [0.4.0] - 2026-09-03

Everything here came out of a second application integrating the gem — one that had put a
handful of its MCP tools behind reeve and was about to guard its write tools next. Two
defects surfaced from reviewing that work, and both were failures of the same kind: the
gem reporting a guarantee it had not actually established.

**The audit-entry contract is unchanged at `2`, so no migration is required.**

Behaviour changes worth reading before upgrading:

- A denied invocation now rolls the tool's work back. A guarded tool that writes and is
  then refused used to leave the write behind.
- A guarded tool that raises after writing now has that write rolled back too.
- The compliance suite now reports tools that never declared a guard, so a suite that
  passed before may legitimately fail now. That is the fix, not a regression — set
  `config.compliance_tools` to what you have certified so far.

### Fixed

- **The compliance suite can see a tool that has no guard.** It walked the guard registry,
  which holds one entry per `guard_with` — so every subject it checked had a guard by
  construction, and `GuardDeclared`, the check whose whole job is naming tools that lack
  one, could not fail. An application with three guarded tools and one that was forgotten
  reported `4 checks, 4 passed`. The gem's own quickstart demonstrated this: it ships a
  deliberately unguarded tool and then asserted that the compliance run passed.

  Tools are now recorded when they include `Reeve::Guard`, declared or not — through
  inheritance too, so an adapter that includes the DSL into a base class once (fast-mcp)
  no longer hides every tool built on it. `Reeve.registry.unguarded_tool_classes` is the
  worklist. A base class that carries the DSL for its subclasses declares itself with
  `reeve_abstract!` rather than being guessed at: inferring "anything with a subclass is a
  base" would silently drop a real tool from the run the moment someone subclassed it.

  **Reeve can only see tools that reached it.** An MCP server dispatching tools reeve was
  never told about is still invisible to it — pass `tools:` to certify the real inventory.

- **A denied invocation no longer leaves the host's data changed.** The envelope
  authorizes before the tool runs, with the model class as the subject because no record
  exists yet, and scopes the return value afterwards. A write tool lives between those two
  points: it fetched a record, changed it, and only then was refused. The caller saw
  `out_of_scope_record`, the ledger recorded a denial — and the row in the database had
  already been rewritten by a principal who could not see it. A `deny` that follows a
  committed write is not a partial guarantee, it is a false statement in the artifact the
  ledger exists to be.

  The tool body now runs in a transaction and a scope denial rolls it back. `requires_new`
  makes it a savepoint, so a transaction the host opened around the invocation is left
  alone — the rollback reaches the tool's work and stops there. Measured overhead is at or
  below noise on a read-only call.

  Two consequences worth knowing:

  - A tool that **writes and then raises** now has that write rolled back too. It was
    already recorded as `tool_error`; the data now matches what the ledger said.
  - A host with no ActiveRecord, or with the library loaded but no connection, keeps the
    previous behaviour — there is nothing to roll back, and neither should be made to fail.

### Added

- **`config.compliance_tools`** — which tools the suite certifies, as an array or a
  callable, defaulting to every tool reeve knows about. A retrofit is the normal state of
  an application adopting this, and now that unguarded tools are reported, one that has
  guarded three of thirty has a red build it cannot honestly turn green. A build expected
  to be red is a build nobody reads. Narrowing the list states what has been certified —
  a claim that can go green and stay green as the list grows.

- **`authorize!(record)`** inside a tool body — asks the declared policy about one record
  and returns it, raising `DeniedError` if the policy says no. For the part of a tool a
  rollback cannot reach: a sent email, a webhook, a written file. A denial raised this way
  carries the policy's own rule into the ledger rather than being filed as `tool_error`,
  and names no record, so a refusal and a record that does not exist still read the same
  (FR-006).

## [0.3.0] - 2026-08-17

Three of the limitations 0.1.0 shipped knowingly are now closed, and the audit-entry
contract is unchanged — **no migration is required to take this release**.

Two of the "Known limitations" under 0.1.0 below no longer hold, and are left in place
because that section records what was true of that release:

- *"A transaction the host wraps around an invocation takes the ledger row with it"* —
  `IsolatedRecorder` closes it where the database has concurrent writers.
- *"CI runs SQLite only"* — the suite now runs on PostgreSQL and MySQL too.

Still open from that list: an unscoped fetch by id disclosing existence, a scope-less type
needing to be tied to its policy, `AuditCoverage` proving one invocation rather than every
one, and the fast-mcp adapter needing Ruby 3.1+.

### Added

- **`Reeve::Audit::IsolatedRecorder`** — the ledger row on a connection of its own, which
  closes the R5 limitation the first release documented rather than fixed. The default
  recorder writes in a savepoint: the trace survives a rollback by the *tool*, but a
  transaction the *host* wrapped around the whole invocation takes the row with it, and
  the calls most worth auditing are exactly the ones that rolled back. A transaction on
  one connection cannot roll back an INSERT committed on another.

  ```ruby
  config.audit_recorder = Reeve::Audit::IsolatedRecorder
  ```

  Opt-in rather than the default, because it cannot work everywhere the default does: on
  SQLite an open transaction holds the database write lock, so a second connection would
  block until it timed out and fail every guarded call. It raises `ConfigurationError`
  there rather than degrading quietly, and `IsolatedRecorder.available?` answers the
  question in an initializer for a host that develops on SQLite and deploys on PostgreSQL.
  The default recorder's warning now names it.

  Worth deciding knowingly: this also keeps the row when the host rolls back an
  invocation it meant to undo entirely. A ledger of what was *attempted* is the intended
  reading of Constitution II, but it is a choice.

- **CI runs the suite on PostgreSQL and MySQL as well as SQLite.** The gem claims to work
  on every database ActiveRecord supports — the ledger stores `invocation_id` as a string
  rather than a native `uuid` precisely so that holds — and until now that claim had only
  ever been executed against SQLite. The three engines disagree about exactly what this
  gem leans on: what `t.json` becomes, what a boolean literal is, what
  `change_column_default` does to a NOT NULL column, and how a savepoint behaves inside a
  transaction the caller opened. Select an engine with `DB=postgresql` or `DB=mysql2`
  (`DB=postgresql bundle install` first — the drivers are `install_if`-gated so the
  default install needs no native client libraries).

  All 545 examples pass on all three. The one portability defect it found was in the
  `reeve:upgrade` spec rather than the library: a fixture row inserted `0` into boolean
  columns, which is a boolean on SQLite and MySQL and a type error on PostgreSQL. The
  `change_column_default` the upgrade migration depends on behaves identically on all
  three, which was the specific thing worth knowing after shipping it against SQLite only.

- **`bin/rails generate reeve:upgrade`** — brings an existing ledger up to the current
  audit-entry contract. It asks the table which columns it has and emits only the steps
  that are missing, so it is a no-op on a current ledger and safe to run twice before
  migrating. Replaces the hand-written `add_column` the 0.2.0 notes had to give.
  ([#11](https://github.com/vicmaster/reeve/issues/11))
- `contracts/audit-entry.md` states the rule the upgrade path depends on: **changes to the
  table must be additive**, and a new column must be nullable or carry a default that is
  true of the rows already written. An append-only ledger has no honest value to backfill
  into a historical row. A change that cannot be expressed additively is a new table, not
  a new version of this one.

### Fixed

- `Checks::ContractVersion` names `reeve:upgrade` when the table is missing a column. It
  said `reeve:install`, which is wrong for exactly the case it fires in: the table exists,
  so Rails resolves that migration by name and either emits nothing or offers to overwrite
  one that has already run — which does not touch the database and destroys the record of
  what was applied. The install generator now says the same thing on its way out.

## [0.2.0] - 2026-08-12

Everything here came out of running 0.1.0 against a real Rails 8.1 application rather than
against its own test suite. The Pundit fix is the one that blocks adoption.

**Audit-entry contract version: `1` → `2`.** Two changes, one bump.

`metadata` was written NULL on every row through version 1 and now carries what the caller
passed. Anything mapping version 1 rows could reasonably have read that column as always
empty, and this project's own versioning rule calls a change in what a value means MAJOR —
hence 0.2.0 rather than a patch.

New non-null `contract_version` column, stamped on every row. Version 1 rows could not
name their own shape, which is exactly what made the `metadata` change ambiguous to a
reader: on a version 1 row a NULL `metadata` means "never recorded", on a version 2 row it
means "the caller passed none". Stamping the row settles that at read time instead of
requiring a reader to know when the writing gem was deployed, and it makes every future
bump legible on the row. It also gives `Checks::ContractVersion` real teeth — a stale
table now fails on the missing column even when a bump was purely semantic.

**Upgrading from 0.1.0:**

- Re-run `bin/rails generate reeve:install` and migrate, or add the column by hand:
  `add_column :reeve_audit_entries, :contract_version, :integer, null: false, default: 1`
  — `default: 1` is correct for existing rows, since that is the contract they were
  written under. Drop the default afterwards if you prefer; the recorder always sets it.
- A host pinning `Reeve::Checks::ContractVersion.new(expected: 1)` moves it to `2`.
- **A custom `audit_recorder` that writes to `Reeve::Audit::Entry` must now set
  `contract_version`.** The model rejects a row without it.

### Added

- README: **Wrapping your own JSON-RPC server** — the integration path for a Rails app
  that already exposes `/mcp` from its own controller and tool registry. Covers mapping
  JSON-RPC tool names to `Reeve.invoke`, passing request headers as `metadata`, resolving
  the principal from `Current.user` or a bearer token while keeping the host's existing
  authentication, adopting one tool at a time through `:allow_with_warning`, and pointing
  the compliance checks at the host's own dispatcher. The recipe is executed by
  `spec/reeve/integrations/custom_dispatcher_spec.rb` rather than only written down.
  ([#5](https://github.com/vicmaster/reeve/issues/5))

### Fixed

- `metadata` passed to `Reeve.invoke` is written to the ledger. The column, the recorder
  mapping and the contract check all existed, but `Context#to_h` did not carry the value,
  so `metadata` was NULL on every call ever recorded — including the header hash the
  fast-mcp adapter collects. It is redacted on the way in, by the same redactor and the
  same declared names as the arguments, so `Authorization` does not land in the ledger.
  This is the change behind the contract-version bump above.
- `contracts/audit-entry.md` no longer claims the contract version is "recorded in the
  initializer". It never was — which is what prompted the `contract_version` column above,
  so that from contract 2 the claim is simply true.
- The envelope-overhead spec compares the fastest call on each side rather than the mean
  of two separately-timed windows. A single GC pause or scheduler preemption landing in
  one window and not the other lands whole in the difference — 300ms over fifty runs is
  6ms per call against a 5ms budget, from a busy machine rather than a regression. It
  loses no sensitivity: a regression is paid on every call, so it slows the fastest trial
  too. Verified both ways — an injected one-off stall moves the measurement from 6.65ms to
  0.23ms, and 6ms added to every call still fails at 7.13ms.
- The spec suite declares UTF-8 (`spec/spec_helper.rb`). The README-spec encoding bug was
  one instance of five: eleven examples across `readme_spec`, `contract_version_spec`,
  `migration_spec`, `install_generator_spec`, `framework_neutrality_spec`,
  `isolation_spec` and `verification_spec` died on `invalid byte sequence` whenever a file
  was run on its own, and passed in a full run only because some other file happened to
  set the encoding first. Every spec file now passes in isolation, and the suite passes
  under `LC_ALL=C`.
- A Pundit policy that inherits its `Scope` from a base policy (`class LeadPolicy <
  LeadBasePolicy`) is now recognised. Policy detection looked only at the policy's own
  namespace, so the ordinary Pundit inheritance pattern was refused at declaration time
  with `ConfigurationError`. Detection now walks the policy's ancestry, stopping before
  `Object` so a top-level `Scope` constant still cannot make an unrelated class look
  Pundit-shaped. ([#3](https://github.com/vicmaster/reeve/issues/3))
- `lib/reeve.rb` no longer describes the kernel as unreleased work in progress. The note
  belonged to the 0.0.1 name-claim release and contradicted 0.1.0 for anyone reading the
  installed gem. ([#4](https://github.com/vicmaster/reeve/issues/4))
- The README compliance specs read the file as UTF-8. Under a POSIX locale they read it
  as US-ASCII and every example failed on the first em dash, so the guarantees they
  exist to enforce were never actually checked.

## [0.1.0] - 2026-08-11

First working release. The published 0.0.1 was a placeholder holding the gem name.

### Added

**Authorization**

- `guard_with SomePolicy` declares the policy governing a tool. A tool without one is
  denied (`no_guard_declared`) unless the host opts into `unguarded_tools =
  :allow_with_warning`, which runs the tool unscoped and records `guard: "none"`.
- `redact :argument_name` keeps an argument's value out of the ledger while keeping its
  name.
- `scoped(Model)` returns the policy-scoped relation inside a tool body. It is how a
  guarded tool returns anything that is not a record: a count or a summary computed from
  `scoped(...)` is safe because the tool never held unscoped data. A derived value
  returned without it is denied (`unscoped_derived_result`).
- Policy adapters for plain objects and for Pundit, behind one two-method protocol
  (`authorize`, `scope`). `:auto` picks one and reports which through
  `Reeve.config.resolved_policy_adapter`. Neither Pundit nor any authorization library is
  a runtime dependency.
- Per-record scoping for relations, arrays, single records, mixed types and derived
  values. A single record outside the principal's scope is refused without naming it.

**Audit**

- One append-only `reeve_audit_entries` row per invocation, allowed or denied, recording
  the agent, the principal, the tool, post-redaction arguments, returned identifiers, the
  outcome, the rule that decided, and why it decided (`detail`).
- The write happens in its own transaction, so a tool that raises and rolls back its own
  work still leaves a trace — the invocations most worth recording are the ones that
  failed.
- A failed ledger write fails the invocation. `audit_failure_mode = :warn` degrades that
  deliberately and must be opted into.
- `Reeve::Audit::Query` queries the ledger by principal, agent, tool, outcome and time
  range.
- Entries are read-only after insert and refuse to be destroyed; the generated migration
  documents the `GRANT INSERT, SELECT` that enforces what a library cannot.

**Testing kit**

- Seven framework-neutral checks (`CrossPrincipalLeak`, `AuditCoverage`, `GuardDeclared`,
  `RulePresent`, `RedactionHolds`, `PrincipalRequired`, `ContractVersion`) plus
  `Checks.run_all`, all plain Ruby that loads no test framework.
- RSpec front-end (`require "reeve/rspec"`): `deny_access_for`, `audit_every_call`,
  `pass_reeve_check`, and the `"a reeve-compliant server"` shared example group.
- Minitest front-end (`require "reeve/minitest"`): the same guarantees from a stock
  `rails new` application, with no RSpec installed.
- Failure messages are built by the checks, so all three front-ends emit identical text.

**Adoption**

- `rails generate reeve:install` writes the initializer and the ledger migration.
  `principal_resolver` ships as a TODO, because it is the one thing only the host can
  answer, and reeve denies every call until it is filled in.
- fast-mcp adapter (`require "reeve/fast_mcp"`): the DSL on every tool and the envelope
  around every call, with the principal resolved from the request's headers. Needs Ruby
  3.1+, because fast-mcp does.
- `Reeve.invoke` gives the same guarantees with no Rails, no ActiveRecord and no MCP
  server library.

### Known limitations

Stated here because finding them yourself later is worse than reading them now.

- **A transaction the host wraps around an invocation takes the ledger row with it.** The
  recorder writes in a savepoint, which protects the trace from a transaction the *tool*
  opens and rolls back, but not from one already open around the whole call — a controller
  that wraps each request, or a test suite using transactional fixtures. Reeve detects this
  and warns, naming the invocation. Real isolation needs a second connection and is not
  portable: on SQLite the enclosing transaction holds the write lock and a second
  connection times out. Hosts needing durability there supply their own `audit_recorder`.
- **An unscoped fetch by id still discloses existence.** `Invoice.find_by(id:)` denies for
  a record that exists but belongs to someone else, and returns `nil` for one that does not
  exist. Fetching through `scoped(...)` makes both answers `nil`.
- **A scope-less type must be tied to its policy.** A plain object with an `id` is a
  record, but a type with no relation cannot be checked against a policy scope — only
  against `authorize`, which is often permissive. Such a type is trusted when a policy is
  named for it or a `scoped(...)` call establishes provenance, and denied otherwise.
- **A call that cannot be recorded fails, even when it was already failing.** An
  unrecordable denial raises `AuditWriteError` carrying the denial as `#during`, rather
  than the denial itself. With no recorder configured at all, that is the first thing you
  will see, and it names the missing ledger.
- **`AuditCoverage` proves one invocation is recorded**, not every invocation.
- **The fast-mcp adapter needs Ruby 3.1+**, because fast-mcp depends on dry-schema. The
  core supports 3.0.
- CI runs SQLite only; MySQL and PostgreSQL rest on ActiveRecord's portability.

### Notes

- Ruby 3.0+, Rails 7.0+, zero runtime dependencies.
- Publishing requires MFA on the owner's account (`rubygems_mfa_required`).

## [0.0.1] - 2026-08-11

- Placeholder release reserving the gem name. No functionality.

## Versioning policy

Semantic versioning, with one project-specific rule that follows from what this library
is for:

- **A change that narrows what a tool returns is a security fix and may ship in a patch.**
  If reeve was letting a record through that a policy did not permit, closing that is not
  a breaking change, however much it changes behaviour for someone relying on it.
- **A change that widens access is breaking by definition** — major version, plus a
  migration note saying exactly what became visible that was not visible before.
- Adding a nullable ledger column is minor and leaves the audit-entry contract version
  alone — unless what its absence means, or what an existing value covers, differs between
  rows written before and after it, which is major (contracts 3 and 4 are both examples).
  Removing or renaming a column, or changing what a value means, is major and bumps it.
- A new table beside the ledger that leaves its rows unchanged is minor and leaves the
  contract alone (`reeve_audit_retentions`, 0.8.0).
- The audit-entry contract version is `4`.
