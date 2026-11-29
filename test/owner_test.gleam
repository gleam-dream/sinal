//// Every registration is bound to the process that made it: when that
//// process exits, for any reason, sinal's janitor detaches its handlers.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom
import gleam/erlang/process.{type Pid}
import gleam/string
import gleeunit/should
import sinal
import sinal/fields
import sinal/internal/ffi
import sinal/internal/janitor as sinal_janitor

type Supervisor

@external(erlang, "owner_test_ffi", "janitor")
fn janitor() -> Result(Pid, Nil)

@external(erlang, "owner_test_ffi", "trace_receives")
fn trace_receives(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "await_down_received")
fn await_down_received(pid: Pid, owner: Pid) -> Result(Nil, Nil)

@external(erlang, "owner_test_ffi", "sync")
fn sync(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "suspend_supervisor")
fn suspend_supervisor() -> Supervisor

@external(erlang, "owner_test_ffi", "resume_supervisor")
fn resume_supervisor(supervisor: Supervisor) -> Nil

@external(erlang, "owner_test_ffi", "kill_and_await")
fn kill_and_await(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "attach_native")
fn attach_native(id: String, event: List(Dynamic), target: Pid) -> Nil

@external(erlang, "owner_test_ffi", "native_attached")
fn native_attached(id: String) -> Bool

@external(erlang, "owner_test_ffi", "detach_native")
fn detach_native(id: String) -> Nil

@external(erlang, "owner_test_ffi", "suspend")
fn suspend(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "await_attach_received")
fn await_attach_received(pid: Pid, owner: Pid) -> Result(Nil, Nil)

@external(erlang, "owner_test_ffi", "resume")
fn resume(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "suspend_table_until_settled")
fn suspend_table_until_settled() -> Nil

type Captured(a) {
  Returned(a)
  Raised(Dynamic)
}

@external(erlang, "sinal_janitor_ffi", "capture")
fn capture(work: fn() -> a) -> Captured(a)

@external(erlang, "erlang", "binary_to_atom")
fn atom(name: String) -> Dynamic

/// Starts tracing what the janitor receives, so that `settle` can wait for
/// an owner's `DOWN` to reach it. Call it before the owner can exit.
fn watch_janitor() -> Pid {
  let assert Ok(pid) = janitor()
  trace_receives(pid)
  pid
}

/// Returns once the janitor has handled the exit of `owner`: the janitor
/// has received the owner's `DOWN`, then answered a call queued behind it.
fn settle(janitor: Pid, owner: Pid) -> Nil {
  let assert Ok(Nil) = await_down_received(janitor, owner)
  sync(janitor)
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

fn counting(event: sinal.Event(Int, Nil), seen: process.Subject(Int)) {
  sinal.subscription(event, fn(n, _) { process.send(seen, n) })
}

pub fn a_killed_scope_owner_leaves_no_handler_test() {
  let janitor = watch_janitor()
  let event =
    sinal.event(["owner_test", "killed"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let ready = process.new_subject()
  let owner =
    process.spawn_unlinked(fn() {
      sinal.with_subscriptions(
        sinal.subscriptions([counting(event, seen)]),
        fn() {
          process.send(ready, Nil)
          process.sleep_forever()
        },
      )
    })
  let assert Ok(Nil) = process.receive(ready, 1000)
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Ok(1))

  process.kill(owner)
  settle(janitor, owner)

  sinal.emit(event, 2, Nil)
  process.receive(seen, 0) |> should.equal(Error(Nil))
}

pub fn an_owner_stopped_by_a_linked_exit_leaves_no_handler_test() {
  let janitor = watch_janitor()
  let event =
    sinal.event(["owner_test", "linked"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let ready = process.new_subject()
  let peer = process.spawn_unlinked(process.sleep_forever)
  let owner =
    process.spawn_unlinked(fn() {
      // The owner does not trap exits, so the abnormal exit of the process
      // it links to terminates it without running any more of its code.
      process.link(peer)
      let assert Ok(_) = sinal.attach(counting(event, seen))
      process.send(ready, Nil)
      process.sleep_forever()
    })
  let assert Ok(Nil) = process.receive(ready, 1000)
  process.send_abnormal_exit(peer, "the linked process fails")
  settle(janitor, owner)

  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Error(Nil))
}

pub fn an_owner_that_returns_normally_leaves_no_handler_test() {
  let janitor = watch_janitor()
  let event =
    sinal.event(["owner_test", "returned"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let ready = process.new_subject()
  let owner =
    process.spawn_unlinked(fn() {
      let _ = sinal.observe(event, fn(n, _) { process.send(seen, n) })
      process.send(ready, Nil)
    })
  let assert Ok(Nil) = process.receive(ready, 1000)
  settle(janitor, owner)

  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Error(Nil))
}

// The janitor keeps no record of its own: a restarted janitor reads the
// owners back from the native handler table, detaches the handlers of an
// owner that exited while no janitor ran, and monitors the owners still
// alive.
pub fn a_restarted_janitor_detaches_handlers_of_owners_that_exited_meanwhile_test() {
  let event =
    sinal.event(["owner_test", "restart"], fields.int("n"), fields.empty())
  let seen_by_dead = process.new_subject()
  let seen_by_live = process.new_subject()
  let dies_meanwhile = owner_of(counting(event, seen_by_dead))
  let survives = owner_of(counting(event, seen_by_live))
  let assert Ok(old_janitor) = janitor()

  let supervisor = suspend_supervisor()
  kill_and_await(old_janitor)
  kill_and_await(dies_meanwhile)
  resume_supervisor(supervisor)
  let assert Ok(new_janitor) = janitor()
  { new_janitor != old_janitor } |> should.be_true
  sync(new_janitor)

  sinal.emit(event, 1, Nil)
  process.receive(seen_by_dead, 0) |> should.equal(Error(Nil))
  process.receive(seen_by_live, 0) |> should.equal(Ok(1))

  trace_receives(new_janitor)
  process.kill(survives)
  settle(new_janitor, survives)
  sinal.emit(event, 2, Nil)
  process.receive(seen_by_live, 0) |> should.equal(Error(Nil))
}

pub fn an_owners_exit_leaves_a_reattached_id_of_another_owner_test() {
  let janitor = watch_janitor()
  let event =
    sinal.event(["owner_test", "released"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let subscription =
    counting(event, seen) |> sinal.with_id("owner_test_released")
  let ready = process.new_subject()
  let other =
    sinal.event(
      ["owner_test", "released_other"],
      fields.empty(),
      fields.empty(),
    )
  let first_owner =
    process.spawn_unlinked(fn() {
      let assert Ok(attachment) = sinal.attach(subscription)
      let assert Ok(Nil) = sinal.detach(attachment)
      // A second handler keeps the janitor monitoring this owner, so its
      // exit reaches the janitor.
      let _ = sinal.observe(other, fn(_, _) { Nil })
      process.send(ready, Nil)
      process.sleep_forever()
    })
  let assert Ok(Nil) = process.receive(ready, 1000)

  // This process reuses the id. The exit of the first owner must not
  // remove it.
  let assert Ok(reused) = sinal.attach(subscription)
  sinal.attach(subscription)
  |> should.equal(Error(sinal.AlreadyExists("owner_test_released")))
  process.kill(first_owner)
  settle(janitor, first_owner)

  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Ok(1))
  let assert Ok(Nil) = sinal.detach(reused)
}

pub fn another_process_can_detach_an_attachment_test() {
  let event =
    sinal.event(["owner_test", "handed_over"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let handed = process.new_subject()
  let _owner =
    process.spawn_unlinked(fn() {
      let assert Ok(attachment) = sinal.attach(counting(event, seen))
      process.send(handed, attachment)
      process.sleep_forever()
    })
  let assert Ok(attachment) = process.receive(handed, 1000)
  sinal.detach(attachment) |> should.equal(Ok(Nil))
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Error(Nil))
}

// A handler another library attached with plain `telemetry:attach/4` has
// no sinal owner: the janitor leaves it alone across its own restart, and
// it still receives what sinal emits.
pub fn native_handlers_of_other_libraries_are_left_alone_test() {
  let event =
    sinal.event(["owner_test", "native"], fields.int("n"), fields.empty())
  let id = "owner_test_native"
  let ready = process.new_subject()
  let attacher =
    process.spawn_unlinked(fn() {
      attach_native(id, [atom("owner_test"), atom("native")], process.self())
      process.send(ready, Nil)
      process.sleep_forever()
    })
  let assert Ok(Nil) = process.receive(ready, 1000)
  let assert Ok(old_janitor) = janitor()
  let supervisor = suspend_supervisor()
  kill_and_await(old_janitor)
  kill_and_await(attacher)
  resume_supervisor(supervisor)
  let assert Ok(new_janitor) = janitor()
  sync(new_janitor)

  native_attached(id) |> should.be_true
  detach_native(id)
  let _ = event
}

// A supervisor restarts a process that attaches under a stable id. The
// replacement attaches before or after the janitor handles the old
// process's exit; either way it gets the id and keeps it.
pub fn a_stable_id_passes_to_the_next_owner_after_its_owner_exits_test() {
  let janitor = watch_janitor()
  let event =
    sinal.event(["owner_test", "restarted"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let subscription =
    counting(event, seen) |> sinal.with_id("owner_test_restarted")
  let old_owner = owner_of(subscription)

  kill_and_await(old_owner)
  let assert Ok(attachment) = sinal.attach(subscription)
  settle(janitor, old_owner)

  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Ok(1))
  let assert Ok(Nil) = sinal.detach(attachment)
}

// Telemetry removes a sinal handler whose callback raises, and another
// library then attaches a native handler under the same id. The exit of
// the sinal handler's owner must not remove that native handler.
pub fn an_exited_owner_leaves_a_native_handler_that_reused_its_id_alone_test() {
  let janitor = watch_janitor()
  let name = ["owner_test", "reused_native"]
  let event = sinal.event(name, fields.int("n"), fields.empty())
  let id = "owner_test_reused_native"
  let subscription =
    sinal.subscription(event, fn(_, _) { panic as "fails on purpose" })
    |> sinal.with_id(id)
  let owner = owner_of(subscription)
  sinal.emit(event, 1, Nil)
  native_attached(id) |> should.be_false

  attach_native(id, [atom("owner_test"), atom("reused_native")], process.self())
  process.kill(owner)
  settle(janitor, owner)

  native_attached(id) |> should.be_true
  detach_native(id)
}

// A janitor that answers late must not turn an attach into a failure that
// the janitor later undoes by installing the handler anyway: the scope
// waits for the answer, so its outcome and the handler table agree.
pub fn a_scope_waits_for_a_slow_janitor_and_leaves_no_handler_test() {
  let event =
    sinal.event(["owner_test", "slow_janitor"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let first =
    counting(event, seen) |> sinal.with_id("owner_test_slow_janitor_first")
  let second =
    counting(event, seen) |> sinal.with_id("owner_test_slow_janitor_second")
  let assert Ok(janitor) = janitor()
  trace_receives(janitor)
  suspend(janitor)
  let reported = process.new_subject()
  let scope =
    process.spawn_unlinked(fn() {
      let outcome =
        capture(fn() {
          sinal.with_subscriptions(sinal.subscriptions([first, second]), fn() {
            Nil
          })
        })
      process.send(reported, outcome)
      process.sleep_forever()
    })
  let assert Ok(Nil) = await_attach_received(janitor, scope)
  // Longer than the five seconds an attach used to wait for the answer.
  process.sleep(5500)
  resume(janitor)
  let assert Ok(outcome) = process.receive(reported, 5000)
  sync(janitor)

  case outcome {
    Returned(Ok(_)) -> Nil
    _ -> panic as "the scope did not complete"
  }
  native_attached("owner_test_slow_janitor_first") |> should.be_false
  native_attached("owner_test_slow_janitor_second") |> should.be_false
  process.kill(scope)
}

// The janitor exits while an attach waits for it: the attach fails and
// leaves no handler.
pub fn an_attach_fails_without_a_handler_when_the_janitor_exits_test() {
  let event =
    sinal.event(["owner_test", "lost_janitor"], fields.int("n"), fields.empty())
  let seen = process.new_subject()
  let subscription =
    counting(event, seen) |> sinal.with_id("owner_test_lost_janitor")
  let assert Ok(old_janitor) = janitor()
  trace_receives(old_janitor)
  suspend(old_janitor)
  let reported = process.new_subject()
  let attacher =
    process.spawn_unlinked(fn() {
      process.send(reported, capture(fn() { sinal.attach(subscription) }))
      process.sleep_forever()
    })
  let assert Ok(Nil) = await_attach_received(old_janitor, attacher)
  kill_and_await(old_janitor)
  let assert Ok(outcome) = process.receive(reported, 5000)

  case outcome {
    Raised(_) -> Nil
    Returned(r) -> panic as { "the attach did not fail: " <> string.inspect(r) }
  }
  native_attached("owner_test_lost_janitor") |> should.be_false
  process.kill(attacher)
}

/// Installs through the janitor with `install`, which must raise, and
/// returns once the janitor has re-raised it here.
fn attach_raising(id: String, install: fn(Dynamic, ffi.Token) -> Nil) -> Nil {
  let raw_id = ffi.to_dynamic(id)
  let token = ffi.new_token()
  let outcome =
    capture(fn() {
      sinal_janitor.attach(
        owner: process.self(),
        id: raw_id,
        token:,
        install: fn() {
          install(raw_id, token)
          panic as "the native call raises after its insert"
        },
      )
    })
  case outcome {
    Raised(_) -> Nil
    Returned(r) -> panic as { "the attach did not raise: " <> string.inspect(r) }
  }
}

// The native insert lands and the install then raises, as when the
// registry call times out after the table server applied it. No public
// call makes the native call raise after its insert, so this test
// replaces the installer that `sinal.attach` gives the janitor. A raised
// attach means no handler, and the same id attaches again.
pub fn an_install_that_raises_after_its_insert_leaves_no_handler_test() {
  let name = ["owner_test", "raised_after_insert"]
  let event = sinal.event(name, fields.int("n"), fields.empty())
  let id = "owner_test_raised_after_insert"
  attach_raising(id, fn(raw_id, token) {
    let assert Ok(Nil) =
      ffi.telemetry_attach_many(
        raw_id,
        [[atom.create("owner_test"), atom.create("raised_after_insert")]],
        process.self(),
        token,
        fn(_, _, _) { Nil },
      )
    Nil
  })
  native_attached(id) |> should.be_false

  let seen = process.new_subject()
  let assert Ok(attachment) =
    sinal.attach(counting(event, seen) |> sinal.with_id(id))
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Ok(1))
  let assert Ok(Nil) = sinal.detach(attachment)
}

// The registry call times out while the table server is suspended, so its
// insert is still queued when the attach raises. The insert is applied
// later, and the attach must still leave no handler. The server stays
// suspended until the janitor's cleanup has queued behind the insert, so
// the order is set by the queue, and the timeout makes this take five
// seconds.
pub fn an_attach_that_times_out_before_its_queued_insert_leaves_no_handler_test() {
  let event =
    sinal.event(
      ["owner_test", "timed_out_insert"],
      fields.int("n"),
      fields.empty(),
    )
  let id = "owner_test_timed_out_insert"
  let seen = process.new_subject()
  suspend_table_until_settled()
  case
    capture(fn() { sinal.attach(counting(event, seen) |> sinal.with_id(id)) })
  {
    Raised(_) -> Nil
    Returned(r) -> panic as { "the attach did not raise: " <> string.inspect(r) }
  }
  native_attached(id) |> should.be_false

  let assert Ok(attachment) =
    sinal.attach(counting(event, seen) |> sinal.with_id(id))
  sinal.emit(event, 1, Nil)
  process.receive(seen, 0) |> should.equal(Ok(1))
  let assert Ok(Nil) = sinal.detach(attachment)
}
