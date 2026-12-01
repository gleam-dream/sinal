# Own subscriptions in a Sinal table behind one bridge per event

<a id="adr-0020"></a>

Date: 2026-11-29
Status: Accepted. Supersedes [ADR 0016](0016-bind-every-registration-to-its-owner-through-sinals-janitor.md), except its rule that every registration has an owner, and the dispatch point of [ADR 0001](0001-dispatch-through-the-shared-native-telemetry-registry.md).

## Context

ADR 0016 bound every handler to its owner with a janitor that installed each handler into the native handler table and kept no record of its own. Native `telemetry:attach/4` and `telemetry:detach/1` are synchronous calls to `telemetry_handler_table`, with a 5,000 ms call timeout. Two faults followed from making that table the record of ownership:

1. An install timed out while its insert was still queued at the server. The caller was told the attach failed, the insert landed later, and the handler ran with no attachment; a retry under the same identifier was refused.
2. While the server was stuck, an owner exited. The janitor could not read the table to find the owner's handlers and dropped the owner; a still-queued insert then landed and its handler ran for a dead process.

Each fix proposed for these added machinery (a detach by token after a raised install, a settle barrier, a pending-cleanup retry) and kept the failure in a structure Sinal does not control.

## Decision

- Sinal keeps its subscriptions in its own tables: a named public `duplicate_bag` of rows `{EventName, Id, Token, Owner, Callback}` keyed by event name, with `read_concurrency`, and a named public `set` of reservations `{Id, Token, Owner, EventNames}` keyed by identifier. A trivial holder process owns both, with the application supervisor as heir.
- Native telemetry holds one ownerless bridge per exact event name, `{sinal_bridge, EventName}`, with an exported function and no configuration. The bridge looks the event's rows up by the table's name, skips a row whose owner is not alive, runs each callback and catches what it raises. On a raise it removes that subscription and emits `[sinal, handler, failure]`; otherwise it deletes nothing. It never raises, so telemetry never detaches it.
- Attach runs in the owner: reserve the identifier, ensure each event's bridge, insert the rows, then ask the janitor to monitor the owner. Ensuring a bridge first lists the event's handlers with the public `telemetry:list_handlers/1`, which reads the handler table directly without calling its server, and keeps only the exact bridge id; so only a new event name calls `telemetry:attach/4`. When that call finds the telemetry application stopped, attach starts it and tries once more. This keeps attach working in scripts and releases that do not list telemetry; the cost is that whoever stops telemetry loses every native handler on the node, and Sinal restores only its own bridges. A bridge attach that raises releases the reservation before the attach re-raises; no row exists, so there is no rollback after insertion and a failed attach never runs.
- Detach runs in the caller and deletes the rows, then the reservation only while it names the attachment's token.
- The janitor monitors owners and deletes their rows and reservations on `DOWN`; a restarted janitor rescans the tables; a periodic sweep removes rows of owners that are not alive and attaches missing bridges from a separate process.
- `sinal.handlers` lists subscriptions, which `:telemetry.list_handlers/1` no longer shows.

## Why

- Fault 1 disappears: the only native call an attach can make inserts an ownerless bridge, whose late landing is harmless, and the subscription row is written only after it succeeded. Fault 2 disappears: owner cleanup is an ETS delete in Sinal's tables, with no call to the handler table server, and the bridge's liveness check stops a dead owner's row from running even before that delete.
- Mature BEAM registries tie a registration to a process the same way, in a table they own, with the owning server watching the registrants: gproc's server monitors each registrant and removes its entries on `DOWN` (`gproc.erl`, `handle_info({'DOWN', ...})` calls `process_is_down/1`); OTP's `pg` scope process monitors joined processes and keeps groups in its own named ETS table (`kernel/src/pg.erl`); Elixir's `Registry` partitions own their ETS tables, link to registrants and trap exits to remove them (`lib/elixir/lib/registry.ex`, `handle_info({:EXIT, pid, _}, ...)`). None of them records ownership in a table another application owns.
- A prototype of this design ran 180 s of randomized fault injection (28,000 owner kills, 120 janitor and 80 holder kills, 24 handler table suspensions of up to 7 s, 374 external bridge detaches, concurrent same-id racers) with no violation: no callback of a failed attach ran, no row of a dead owner ran after its death was observable, every live subscription stayed listed with a bridge, and killing every owner drained the table. Inserting before the bridge, with a rollback, needed a rollback that can itself be interrupted; it was rejected for the bridge-first order.
- Measured on the prototype (OTP 28, 10 schedulers, Apple silicon): a bag lookup by table name with the liveness check ran about as fast as native dispatch from 10 subscribers up and faster at 100 and 1,000, while a table identifier carried in the handler configuration collapsed 40-emitter throughput with no subscriber from about 34 million to about 11 million emits per second. Attach and detach pairs under churn rose from about 6,000 to about 56,000 per second. With one subscriber, native dispatch stays faster.
- The repository benchmark, run on `main` and on this change on one machine (docs/BENCHMARKS.md), agrees: one typed subscriber costs about 316 ns per emit instead of about 237 ns, 10 cost about the same, 100 slightly less, concurrent throughput to 10 subscribers is about 15% lower, and an attach with a detach takes about 1.9 µs instead of about 8.1 µs.

## Consequences

- Breaking for native code: `:telemetry.list_handlers/1` shows one bridge per event name instead of each subscription; a `with_id` identifier is Sinal's and cannot be detached with `:telemetry.detach/1`; a failing subscription is reported as `[sinal, handler, failure]`, without `handler_config`, instead of `[telemetry, handler, failure]`. docs/MIGRATION.md lists what to change.
- Sinal uses only telemetry's public API, and a test fails if its source calls any other telemetry module. `telemetry:list_handlers/1` matches by prefix, so finding a bridge scans the native handler table; that cost falls on the first attach to an event and on the janitor's sweep, not on emission.
- One bridge per event name ever subscribed stays attached for the life of the node; event names come from source, so their number is bounded.
- When the holder exits, the supervisor inherits the tables and logs one unexpected `ETS-TRANSFER` message per table; the tables then live as long as the application. Stopping the `sinal` application deletes every subscription.
- The table is public: any process can read the typed closures in it, as native code could read handler configurations before.
- Owner cleanup scans Sinal's tables for the owner's rows; the janitor keeps one monitor per owner and a sweep every second.
