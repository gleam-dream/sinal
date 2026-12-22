//// Helpers that several test files share: native telemetry handlers and
//// events, as another library would attach and send them, exceptions as
//// native terms, and processes that own subscriptions.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}
import sinal

/// Attaches `callback` under `id` to `events` with `telemetry:attach_many`.
@external(erlang, "subscriber_table_test_ffi", "native_attach")
pub fn attach(
  id: Dynamic,
  events: List(List(Atom)),
  callback: fn(List(Atom), Dynamic, Dynamic) -> Nil,
) -> Result(Nil, Nil)

@external(erlang, "subscriber_table_test_ffi", "native_detach")
pub fn detach(id: Dynamic) -> Result(Nil, Nil)

/// A native map with atom keys, as a foreign producer would build it.
@external(erlang, "scope_test_ffi", "native_map")
pub fn map(pairs: List(#(String, Dynamic))) -> Dynamic

/// Executes an event through telemetry, past Sinal's encoding and routes.
@external(erlang, "scope_test_ffi", "native_emit")
pub fn emit(name: List(String), measurements: Dynamic, metadata: Dynamic) -> Nil

pub type Caught(a) {
  Returned(value: a)
  CaughtException(class: String, reason: Dynamic, stacktrace: Dynamic)
}

@external(erlang, "scope_test_ffi", "catch_exception")
pub fn catch_exception(work: fn() -> a) -> Caught(a)

/// Whether `stacktrace` has a frame of `module:function`.
@external(erlang, "scope_test_ffi", "has_origin_frame")
pub fn has_origin_frame(
  stacktrace: Dynamic,
  module: String,
  function: String,
) -> Bool

/// The process of sinal's janitor.
@external(erlang, "owner_test_ffi", "janitor")
pub fn janitor() -> Result(Pid, Nil)

/// Suspends an OTP process: it handles no message until `resume`.
@external(erlang, "owner_test_ffi", "suspend")
pub fn suspend(pid: Pid) -> Nil

@external(erlang, "owner_test_ffi", "resume")
pub fn resume(pid: Pid) -> Nil

/// Kills a process and returns once it is dead.
@external(erlang, "owner_test_ffi", "kill_and_await")
pub fn kill_and_await(pid: Pid) -> Nil

/// A subscription that sends each measurement to `seen`.
pub fn counting(
  event: sinal.Event(Int, Nil),
  seen: process.Subject(Int),
) -> sinal.Subscription {
  sinal.subscription(event, fn(n, _) { process.send(seen, n) })
}

/// Spawns a process that attaches `subscription`, reports ready and waits.
pub fn owner_of(subscription: sinal.Subscription) -> Pid {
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
