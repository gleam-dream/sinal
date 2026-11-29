//// The janitor: one process of sinal's own OTP application that removes
//// the subscriptions of every owner that exits, and repairs what the
//// subscriber table and the native bridges can lose.
////
//// `sinal.attach` writes a subscription to the subscriber table in the
//// owner itself, then asks the janitor to monitor the owner. On the owner's
//// `DOWN` the janitor deletes the owner's rows and reservations. Both are
//// ETS operations on Sinal's own tables, so no cleanup waits on native
//// telemetry's handler table server.
////
//// The tables are the one record. The janitor keeps only one monitor per
//// owner: a restarted janitor reads the owners back from the tables and
//// monitors them again, and an owner that exited while no janitor ran
//// delivers its `DOWN` at once. A periodic sweep removes the rows of owners
//// that are no longer alive, monitors any owner it does not, and attaches
//// again a bridge that foreign code detached, from a separate process so
//// that a stuck handler table server never blocks the janitor.

import gleam/dict.{type Dict}
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision

/// The janitor's messages.
pub opaque type Message {
  Watch(owner: Pid)
  Sweep(done: Option(process.Subject(Nil)))
  OwnerDown(process.Down)
}

/// The owners the janitor monitors, each with its monitor, and the process
/// that is attaching missing bridges, if any.
type State {
  State(
    self: process.Subject(Message),
    owners: Dict(Pid, process.Monitor),
    healer: Option(Pid),
  )
}

@external(erlang, "sinal_janitor_ffi", "name")
fn name() -> process.Name(Message)

@external(erlang, "sinal_subscribers_ffi", "owners")
fn owners() -> List(Pid)

@external(erlang, "sinal_subscribers_ffi", "dead_owners")
fn dead_owners() -> List(Pid)

@external(erlang, "sinal_subscribers_ffi", "remove_owner")
fn remove_owner(owner: Pid) -> Nil

@external(erlang, "sinal_subscribers_ffi", "missing_bridges")
fn missing_bridges() -> List(List(Atom))

@external(erlang, "sinal_subscribers_ffi", "attach_bridges")
fn attach_bridges(names: List(List(Atom))) -> Nil

/// How long the janitor may take to start.
const init_timeout = 5000

/// How often the janitor sweeps, in milliseconds.
const sweep_interval = 1000

/// The janitor's child specification, for sinal's application supervisor.
pub fn supervised() -> supervision.ChildSpecification(Nil) {
  supervision.worker(start)
}

fn start() -> Result(actor.Started(Nil), actor.StartError) {
  actor.new_with_initialiser(init_timeout, fn(subject) {
    // The actor registers its name before this runs. An owner that attaches
    // from now on either reaches this incarnation with `Watch`, or wrote its
    // rows earlier and is in the tables read here.
    let state = list.fold(owners(), State(subject, dict.new(), None), watch)
    let _ = process.send_after(subject, sweep_interval, Sweep(None))
    actor.initialised(state)
    |> actor.selecting(
      process.new_selector()
      |> process.select(subject)
      |> process.select_monitors(OwnerDown),
    )
    |> Ok
  })
  |> actor.named(name())
  |> actor.on_message(handle_message)
  |> actor.start
}

fn handle_message(
  state: State,
  message: Message,
) -> actor.Next(State, Message) {
  case message {
    Watch(owner:) -> actor.continue(watch(state, owner))
    OwnerDown(process.ProcessDown(pid:, ..)) -> {
      remove_owner(pid)
      actor.continue(State(..state, owners: dict.delete(state.owners, pid)))
    }
    OwnerDown(process.PortDown(..)) -> actor.continue(state)
    Sweep(done:) -> {
      case done {
        None -> {
          let _ = process.send_after(state.self, sweep_interval, Sweep(None))
          Nil
        }
        Some(_) -> Nil
      }
      actor.continue(sweep_tables(state, done))
    }
  }
}

fn sweep_tables(state: State, done: Option(process.Subject(Nil))) -> State {
  list.each(dead_owners(), remove_owner)
  let state = list.fold(owners(), state, watch)
  let healing = case state.healer {
    Some(healer) -> process.is_alive(healer)
    None -> False
  }
  case healing, done {
    True, None -> state
    _, _ -> {
      let missing = missing_bridges()
      let healer =
        process.spawn_unlinked(fn() {
          attach_bridges(missing)
          case done {
            Some(done) -> process.send(done, Nil)
            None -> Nil
          }
        })
      State(..state, healer: Some(healer))
    }
  }
}

/// Monitors `owner` unless it is already monitored. Monitoring an owner
/// that already exited delivers its `DOWN` at once.
fn watch(state: State, owner: Pid) -> State {
  case dict.has_key(state.owners, owner) {
    True -> state
    False ->
      State(
        ..state,
        owners: dict.insert(state.owners, owner, process.monitor(owner)),
      )
  }
}

/// Asks the janitor to monitor `owner`, whose subscription is in the table.
/// When no janitor runs, the next one finds the owner in the tables.
pub fn watch_owner(owner: Pid) -> Nil {
  case process.named(name()) {
    Ok(janitor) -> send(janitor, Watch(owner))
    Error(Nil) -> Nil
  }
}

@external(erlang, "sinal_janitor_ffi", "send")
fn send(janitor: Pid, message: Message) -> Nil

/// Runs one sweep now and returns once it is complete, bridges included.
/// Panics when no janitor runs or it exits first.
pub fn sweep() -> Nil {
  let assert Ok(janitor) = process.named(name())
  let done = process.new_subject()
  let monitor = process.monitor(janitor)
  send(janitor, Sweep(Some(done)))
  let answer =
    process.new_selector()
    |> process.select_map(done, Ok)
    |> process.select_specific_monitor(monitor, fn(_) { Error(Nil) })
    |> process.selector_receive_forever
  process.demonitor_process(monitor)
  let assert Ok(Nil) = answer
  Nil
}
