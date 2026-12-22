//// Sinal keeps every subscription in its own table, behind one native
//// bridge handler per event name. These tests inject the faults that the
//// table must survive: a stuck native handler table, killed owners, a
//// restarted janitor or table holder, a bridge detached from outside, and
//// callbacks that raise.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleeunit/should
import sinal
import sinal/fields
import sinal/internal/janitor

@external(erlang, "subscriber_table_test_ffi", "suspend_handler_table")
fn suspend_handler_table() -> Nil

@external(erlang, "subscriber_table_test_ffi", "resume_handler_table")
fn resume_handler_table() -> Nil

@external(erlang, "subscriber_table_test_ffi", "bridge_attached")
fn bridge_attached(name: List(String)) -> Bool

@external(erlang, "subscriber_table_test_ffi", "detach_bridge")
fn detach_bridge(name: List(String)) -> Nil

@external(erlang, "subscriber_table_test_ffi", "table_owner")
fn table_owner() -> Pid

@external(erlang, "subscriber_table_test_ffi", "await_holder_restart")
fn await_holder_restart(holder: Pid) -> Nil

@external(erlang, "subscriber_table_test_ffi", "restart_sinal")
fn restart_sinal() -> Nil

@external(erlang, "subscriber_table_test_ffi", "native_attach")
fn native_attach(
  id: Dynamic,
  events: List(List(Atom)),
  callback: fn(List(Atom), Dynamic, Dynamic) -> Nil,
) -> Result(Nil, Nil)

@external(erlang, "subscriber_table_test_ffi", "native_detach")
fn native_detach(id: Dynamic) -> Result(Nil, Nil)

@external(erlang, "subscriber_table_test_ffi", "failure_record")
fn failure_record(
  measurements: Dynamic,
  metadata: Dynamic,
) -> #(List(String), Dynamic, String)

type Captured(a) {
  Returned(a)
  Raised(Dynamic)
}

@external(erlang, "subscriber_table_test_ffi", "capture")
fn capture(work: fn() -> a) -> Captured(a)

@external(erlang, "subscriber_table_test_ffi", "gather")
fn gather(count: Int, work: fn() -> a) -> #(List(a), List(Pid))

@external(erlang, "owner_test_ffi", "janitor")
fn janitor_pid() -> Result(Pid, Nil)

@external(erlang, "owner_test_ffi", "suspend")
fn suspend(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "resume")
fn resume(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "kill_and_await")
fn kill_and_await(pid: Pid) -> Nil

@external(erlang, "sinal_ffi", "identity")
fn to_dynamic(value: a) -> Dynamic

fn counting(event: sinal.Event(Int, Nil), seen: process.Subject(Int)) {
  sinal.subscription(event, fn(n, _) { process.send(seen, n) })
}

/// Spawns a process that attaches `subscription`, reports ready and waits.
fn owner_of(subscription: sinal.Subscription) -> Pid {
  let ready = process.new_subject()
  let owner =
    process.spawn_unlinked(fn() {
      let assert Ok(_) = sinal.attach(subscription)
      process.send(ready, Nil)
      process.sleep_forever()
    })
  let assert Ok(Nil) = process.receive(ready, 1000)
  owner
}

fn listed(id: String) -> Bool {
  list.any(sinal.handlers(), fn(handler) { handler.name == sinal.StableId(id) })
}

fn owned_by(owner: Pid) -> List(sinal.Handler) {
  list.filter(sinal.handlers(), fn(handler) { handler.owner == owner })
}

// An event that already has a bridge needs no native call, so an attach to
// it answers while the native handler table cannot.
pub fn an_attach_to_a_bridged_event_does_not_wait_for_a_stuck_handler_table_test() {
  let event =
    sinal.event(
      ["subscriber_table", "stuck_bridged"],
      fields.int("n"),
      fields.empty(),
    )
  let first_seen = process.new_subject()
  let second_seen = process.new_subject()
  let first = sinal.observe(event, fn(n, _) { process.send(first_seen, n) })

  suspend_handler_table()
  let second = sinal.attach(counting(event, second_seen))
  sinal.emit(event, 1, Nil)
  resume_handler_table()

  let assert Ok(second) = second
  process.receive(first_seen, 0) |> should.equal(Ok(1))
  process.receive(second_seen, 0) |> should.equal(Ok(1))
  sinal.detach(first) |> should.equal(Ok(Nil))
  sinal.detach(second) |> should.equal(Ok(Nil))
}

// A new event name needs a bridge. While the native handler table does not
// answer, that attach raises, leaves no subscription and frees the id; the
// bridge that lands later runs nothing, and a retry attaches.
pub fn a_failed_bridge_attach_never_runs_and_a_retry_attaches_test() {
  let name = ["subscriber_table", "stuck_new"]
  let event = sinal.event(name, fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let subscription =
    counting(event, seen) |> sinal.with_id("subscriber_table_stuck_new")

  suspend_handler_table()
  let outcome = capture(fn() { sinal.attach(subscription) })
  // Observed while the server is stuck, asserted after it resumes, so a
  // failure cannot leave it suspended for the tests that follow.
  let listed_while_stuck = listed("subscriber_table_stuck_new")
  resume_handler_table()

  listed_while_stuck |> should.be_false
  case outcome {
    Raised(_) -> Nil
    Returned(_) -> panic as "the attach did not fail"
  }
  bridge_attached(name) |> should.be_true
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Error(Nil))

  let assert Ok(attachment) = sinal.attach(subscription)
  sinal.emit(event, 2, Nil)
  process.receive(seen, 0) |> should.equal(Ok(2))
  sinal.detach(attachment) |> should.equal(Ok(Nil))
}

// The bridge skips a subscriber whose owner is not alive, so a killed
// owner's callback never runs, even before the janitor removes its rows.
pub fn a_killed_owners_callback_never_runs_before_cleanup_test() {
  let event =
    sinal.event(
      ["subscriber_table", "dead_owner"],
      fields.int("n"),
      fields.empty(),
    )
  let seen = process.new_subject()
  let assert Ok(janitor) = janitor_pid()
  suspend(janitor)
  let owner = owner_of(counting(event, seen))
  kill_and_await(owner)

  sinal.emit(event, 1, Nil)
  let delivered = process.receive(seen, 0)
  resume(janitor)

  delivered |> should.equal(Error(Nil))
  janitor.sweep()
  owned_by(owner) |> should.equal([])
}

// Removing an owner's subscriptions touches only Sinal's tables, so it
// completes while the native handler table is stuck.
pub fn an_owner_exit_is_cleaned_up_while_the_handler_table_is_stuck_test() {
  let event =
    sinal.event(
      ["subscriber_table", "stuck_exit"],
      fields.int("n"),
      fields.empty(),
    )
  let seen = process.new_subject()
  let keep = sinal.observe(event, fn(_, _) { Nil })
  suspend_handler_table()
  let owner = owner_of(counting(event, seen))
  kill_and_await(owner)
  janitor.sweep()
  let left = owned_by(owner)
  resume_handler_table()

  left |> should.equal([])
  sinal.detach(keep) |> should.equal(Ok(Nil))
}

// The tables outlive their holder: the supervisor inherits them, and every
// subscription keeps delivering across the holder's restart.
pub fn a_restarted_holder_keeps_every_subscription_test() {
  // Sinal's supervisor gives up after three restarts within about five
  // seconds, and other tests kill the janitor. A new supervisor counts from
  // zero, however soon after them this test runs.
  restart_sinal()
  let event =
    sinal.event(["subscriber_table", "holder"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let attachment = sinal.observe(event, fn(n, _) { process.send(seen, n) })
  let holder = table_owner()
  await_holder_restart(holder)

  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Ok(1))
  let later_seen = process.new_subject()
  let later = sinal.observe(event, fn(n, _) { process.send(later_seen, n) })
  sinal.emit(event, 2, Nil)
  process.receive(later_seen, 0) |> should.equal(Ok(2))
  sinal.detach(attachment) |> should.equal(Ok(Nil))
  sinal.detach(later) |> should.equal(Ok(Nil))
}

// Foreign native code can detach a bridge. Deliveries stop until the
// janitor's sweep attaches it again.
pub fn the_sweep_reattaches_a_bridge_detached_from_outside_test() {
  let name = ["subscriber_table", "healed"]
  let event = sinal.event(name, fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let attachment = sinal.attach(counting(event, seen))
  let assert Ok(attachment) = attachment
  detach_bridge(name)
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Error(Nil))

  janitor.sweep()
  bridge_attached(name) |> should.be_true
  sinal.emit(event, 2, Nil)
  process.receive(seen, 0) |> should.equal(Ok(2))
  sinal.detach(attachment) |> should.equal(Ok(Nil))
}

// A callback that raises is removed with all of its events and reported
// as `[sinal, handler, failure]`. The bridge itself never raises, so it
// stays attached and the event's other subscribers keep receiving.
pub fn a_raising_callback_is_removed_and_reported_test() {
  let name = ["subscriber_table", "raises"]
  let other_name = ["subscriber_table", "raises_other"]
  let event = sinal.event(name, fields.int("n"), fields.empty())
  let other = sinal.event(other_name, fields.int("n"), fields.empty())
  let failures = process.new_subject()
  let listener = to_dynamic("subscriber_table_failure_listener")
  let assert Ok(Nil) =
    native_attach(
      listener,
      [[atom.create("sinal"), atom.create("handler"), atom.create("failure")]],
      fn(_, measurements, metadata) {
        process.send(failures, failure_record(measurements, metadata))
      },
    )
  let ran = process.new_subject()
  let seen = process.new_subject()
  let assert Ok(failing) =
    sinal.attach(
      sinal.handler(
        [event, other],
        fn(_, n, _) {
          process.send(ran, n)
          panic as "fails on purpose"
        },
        fn(_, _) { Nil },
      )
      |> sinal.with_id("subscriber_table_raises"),
    )
  let survivor = sinal.observe(event, fn(n, _) { process.send(seen, n) })

  sinal.emit(event, 1, Nil)
  process.receive(ran, 0) |> should.equal(Ok(1))
  let assert Ok(#(failed_name, failed_id, kind)) = process.receive(failures, 0)
  failed_name |> should.equal(name)
  failed_id |> should.equal(to_dynamic("subscriber_table_raises"))
  kind |> should.equal("error")
  process.receive(seen, 0) |> should.equal(Ok(1))
  listed("subscriber_table_raises") |> should.be_false
  bridge_attached(name) |> should.be_true

  sinal.emit(event, 2, Nil)
  sinal.emit(other, 3, Nil)
  process.receive(ran, 0) |> should.equal(Error(Nil))
  process.receive(seen, 0) |> should.equal(Ok(2))
  sinal.detach(failing) |> should.equal(Error(Nil))
  sinal.detach(survivor) |> should.equal(Ok(Nil))
  let assert Ok(Nil) = native_detach(listener)
}

// Many processes attach one stable id at once: exactly one holds it.
pub fn concurrent_attaches_of_one_id_admit_exactly_one_test() {
  let event =
    sinal.event(
      ["subscriber_table", "contended"],
      fields.int("n"),
      fields.empty(),
    )
  let seen = process.new_subject()
  let subscription =
    counting(event, seen) |> sinal.with_id("subscriber_table_contended")
  let #(outcomes, attachers) = gather(32, fn() { sinal.attach(subscription) })

  list.count(outcomes, fn(outcome) {
    case outcome {
      Ok(_) -> True
      Error(_) -> False
    }
  })
  |> should.equal(1)
  list.all(outcomes, fn(outcome) {
    case outcome {
      Ok(_) -> True
      Error(error) -> error == sinal.AlreadyExists("subscriber_table_contended")
    }
  })
  |> should.be_true
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Ok(1))
  process.receive(seen, 0) |> should.equal(Error(Nil))
  list.each(attachers, kill_and_await)
  janitor.sweep()
  listed("subscriber_table_contended") |> should.be_false
}

// `handlers` lists Sinal's registrations, which the native table no longer
// shows: their stable id or label, their events and their owner.
pub fn handlers_lists_every_registration_test() {
  let name = ["subscriber_table", "listed"]
  let other_name = ["subscriber_table", "listed_other"]
  let event = sinal.event(name, fields.int("n"), fields.empty())
  let other = sinal.event(other_name, fields.int("n"), fields.empty())
  let labelled = sinal.observe_labelled(event, "billing", fn(_, _) { Nil })
  let assert Ok(stable) =
    sinal.attach(
      sinal.handler([event, other], fn(_, _, _) { Ok(Nil) }, fn(_, _) { Nil })
      |> sinal.with_label("ignored")
      |> sinal.with_id("subscriber_table_listed"),
    )
  let mine = owned_by(process.self())

  list.contains(
    mine,
    sinal.Handler(
      name: sinal.Labelled("billing"),
      events: [name],
      owner: process.self(),
    ),
  )
  |> should.be_true
  list.contains(
    mine,
    sinal.Handler(
      name: sinal.StableId("subscriber_table_listed"),
      events: [name, other_name],
      owner: process.self(),
    ),
  )
  |> should.be_true
  sinal.detach(labelled) |> should.equal(Ok(Nil))
  sinal.detach(stable) |> should.equal(Ok(Nil))
  listed("subscriber_table_listed") |> should.be_false
}

@external(erlang, "subscriber_stress", "run")
fn stress(duration_ms: Int, seed: Int) -> List(Dynamic)

@external(erlang, "erlang", "system_time")
fn system_time() -> Int

// A bounded randomized run of every fault at once; the seed is in the
// assertion so that a failure can be replayed.
pub fn randomized_faults_leave_the_table_consistent_test() {
  let seed = system_time() % 1_000_000_007
  #(seed, stress(6000, seed)) |> should.equal(#(seed, []))
}

@external(erlang, "subscriber_table_test_ffi", "private_telemetry_references")
fn private_telemetry_references() -> List(String)

// Sinal uses only telemetry's public API: no source file calls a telemetry
// module other than `telemetry`, whose internals can change in any release.
pub fn sinal_calls_only_the_public_telemetry_module_test() {
  private_telemetry_references() |> should.equal([])
}

// Sinal restarts while an attach waits for a new event's bridge: the tables
// that held its reservation are gone. The attach must fail rather than
// write a subscription into the new tables that nothing lists or detaches.
pub fn an_attach_across_a_sinal_restart_leaves_no_hidden_subscription_test() {
  let name = ["subscriber_table", "restarted_during_attach"]
  let event = sinal.event(name, fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let subscription =
    counting(event, seen) |> sinal.with_id("subscriber_table_restarted")
  let reported = process.new_subject()
  suspend_handler_table()
  let attacher =
    process.spawn_unlinked(fn() {
      process.send(reported, capture(fn() { sinal.attach(subscription) }))
      process.sleep_forever()
    })
  // The reservation is listed before the attach asks for the bridge.
  case await_listed("subscriber_table_restarted", reported, 2000) {
    Ok(Nil) -> Nil
    Error(early) -> {
      resume_handler_table()
      kill_and_await(attacher)
      panic as {
        "the attach ended before its reservation was listed: "
        <> string.inspect(early)
      }
    }
  }
  restart_sinal()
  resume_handler_table()
  let assert Ok(outcome) = process.receive(reported, 5000)

  case outcome {
    Raised(_) -> Nil
    Returned(_) -> panic as "the attach did not fail"
  }
  listed("subscriber_table_restarted") |> should.be_false
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Error(Nil))
  kill_and_await(attacher)
}

/// Waits up to about `attempts` milliseconds for `id` to be listed. Returns
/// the attach outcome instead when the attach ends first, or `Nil` after
/// the deadline.
fn await_listed(
  id: String,
  reported: process.Subject(Captured(a)),
  attempts: Int,
) -> Result(Nil, Option(Captured(a))) {
  case listed(id), process.receive(reported, 0) {
    True, _ -> Ok(Nil)
    False, Ok(outcome) -> Error(Some(outcome))
    False, Error(Nil) if attempts <= 0 -> Error(None)
    False, Error(Nil) -> {
      process.sleep(1)
      await_listed(id, reported, attempts - 1)
    }
  }
}
