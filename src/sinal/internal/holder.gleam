//// The holder: a process of sinal's own OTP application that owns the
//// subscriber table and the id reservations, and does nothing else.
////
//// It creates both tables with the application supervisor as heir. Should
//// the holder exit, the supervisor inherits the tables and keeps them for
//// as long as the application runs, so no subscription is lost; the
//// restarted holder finds the tables in place and creates nothing.

import gleam/otp/actor
import gleam/otp/supervision

@external(erlang, "sinal_subscribers_ffi", "create_tables")
fn create_tables() -> Nil

/// The holder's child specification, for sinal's application supervisor.
/// It must start before the janitor, which reads the tables.
pub fn supervised() -> supervision.ChildSpecification(Nil) {
  supervision.worker(fn() {
    actor.new_with_initialiser(5000, fn(_subject) {
      create_tables()
      actor.initialised(Nil) |> Ok
    })
    |> actor.on_message(fn(state, _message) { actor.continue(state) })
    |> actor.start
  })
}
