//// Defines typed telemetry events, attaches handlers to them, and emits
//// them through native BEAM `:telemetry`.
////
//// Describe an event once, as an `Event(measurements, metadata)` built
//// from `sinal/fields` codecs, then `emit` it and `observe` it:
////
//// ```gleam
//// import sinal
//// import sinal/fields
////
//// let finished =
////   sinal.event(
////     ["request", "finished"],
////     fields.int("duration_ms"),
////     fields.string("route"),
////   )
//// let attachment =
////   sinal.observe(finished, fn(duration_ms, route) { record(route, duration_ms) })
//// sinal.emit(finished, 42, "/users")
//// let _ = sinal.detach(attachment)
//// ```
////
//// `measurement_fields` and `metadata_fields` return an event's codecs, so
//// a test can pin the native maps that `emit` sends with `fields.encode`,
//// or assert with `fields.check` that no value would be skipped, without
//// attaching a handler.
////
//// ## Delivery
////
//// Handlers run synchronously in the emitting process, unless the
//// application routed a prefix of the event's name to a forwarder with
//// `sinal/forwarder.route`: then `emit` hands the event to that forwarder's
//// process and returns without waiting for handlers. Sinal catches
//// callback errors, exits and throws; untrappable termination can still
//// stop the executing process. A native map that does not decode
//// skips that one invocation: the handler's failure
//// observer receives the typed `HandlerFailure` (`observe` reports it as
//// a diagnostic: one warning, then a count in `diagnostics`), and
//// the handler stays attached when failure reporting returns normally.
//// A handler that returns an error or crashes is removed, and Sinal emits
//// `[sinal, handler, failure]` with the measurements and metadata of
//// telemetry's own failure event, except `handler_config`. The other
//// handlers of the event keep running.
////
//// ## Registration
////
//// `observe` attaches an infallible handler to one event. A `Subscription`
//// describes any registration: `subscription` for one event, `handler`
//// for several same-shaped events with a fallible handler and a typed
//// failure observer, `with_label` to name the handler in `handlers`, and
//// `with_id` for a stable handler id. `attach` installs one for the lifetime of the calling process,
//// and `attach_all` a group, all or nothing; `with_subscriptions`
//// installs a group for the duration of one function call. Sinal gives
//// every handler a fresh id unless `with_id` names one, so duplicate-id
//// refusal requires `with_id`. Native startup or registry failures can still
//// raise. `observe_labelled` is `observe` with a label. `handlers` lists
//// every subscription on the node.
////
//// Sinal keeps subscriptions in its own table and attaches one native
//// handler, `{sinal_bridge, EventName}`, per event name that has ever been
//// subscribed. The bridge runs the event's subscribers in the emitting
//// process. An attach to an event that has a bridge makes no call to
//// telemetry's handler table server; the first attach to an event name
//// attaches its bridge, and when that native call raises, as when the
//// server does not answer within its timeout, the attach raises and leaves
//// no subscription, so a retry with the same id attaches.
////
//// ## Ownership
////
//// Every handler belongs to the process that attached it, its owner. When
//// the owner exits, for any reason, the handler is detached: a normal
//// return, a crash, a supervisor shutdown, an exit signal from a linked
//// process, or a `kill`. A subscription whose owner is not alive never
//// runs, and Sinal's OTP application runs a janitor process that monitors
//// each owner and removes the owner's subscriptions when its `DOWN`
//// arrives, with a periodic sweep behind it. A handler that must
//// live as long as the application is attached from a long-lived process,
//// such as a supervised actor that attaches it while it starts. A handler
//// another library attached with native `:telemetry.attach` has no sinal
//// owner and is left alone.
////
//// A callback that is already running in another process when its owner
//// exits finishes.
////
//// ## Names are atoms
////
//// Each name segment becomes an atom, and the BEAM never frees an atom. A
//// segment must match `[a-z][a-z0-9_]{0,62}` and must be written in source
//// code, never built from input. An invalid segment, an empty name, an
//// empty `with_id` or a repeated event in `handler` is a definition bug:
//// the constructor panics with a message naming it.
////
//// ## The applications
////
//// Native `:telemetry` keeps the bridges in a process of the `telemetry` OTP
//// application, and the subscriber table and the janitor belong to the
//// `sinal` application. `attach`, `observe` and `with_subscriptions` start
//// both when they are not running, so a script or a release that does not
//// list them still delivers. Without `telemetry`, `emit` reaches no
//// handler. Stopping `telemetry` removes the bridges but not the
//// subscriptions: they deliver again once the janitor's sweep, or the next
//// attach to their event, attaches the bridge again. Do not stop
//// `telemetry` yourself: it holds every native handler on the node, and
//// Sinal restores only its own bridges. Handlers that other libraries
//// attached with native `:telemetry.attach` are lost until they attach again.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import sinal/diagnostic
import sinal/fields.{type FieldError, type Fields}
import sinal/internal/emit
import sinal/internal/ffi
import sinal/internal/janitor
import sinal/internal/name as grammar

/// A typed event: its name and the codecs of its measurements and
/// metadata.
pub opaque type Event(measurements, metadata) {
  Event(
    name: List(Atom),
    measurements: Fields(measurements),
    metadata: Fields(metadata),
  )
}

/// Defines an event. `name` is the native event name, for example
/// `["http_gun", "request", "stop"]`.
///
/// Panics when `name` is empty or a segment breaks the name grammar.
pub fn event(
  name: List(String),
  measurements: Fields(measurements),
  metadata: Fields(metadata),
) -> Event(measurements, metadata) {
  Event(
    name: name_atoms(name, "sinal.event"),
    measurements: measurements,
    metadata: metadata,
  )
}

/// The event's name.
pub fn name(event: Event(m, d)) -> List(String) {
  list.map(event.name, atom.to_string)
}

/// The codec of the event's measurements. A test can encode a value with
/// it to pin the native map that `emit` sends, without attaching a native
/// handler:
///
/// ```gleam
/// fields.encode(sinal.measurement_fields(finished), 42)
/// ```
pub fn measurement_fields(event: Event(m, d)) -> Fields(m) {
  event.measurements
}

/// The codec of the event's metadata, for `fields.encode`, `fields.decode`,
/// `fields.check` and `fields.keys`.
pub fn metadata_fields(event: Event(m, d)) -> Fields(d) {
  event.metadata
}

/// Emits an event. Handlers run in the caller before `emit` returns,
/// unless the application routed a prefix of the event's name with
/// `sinal/forwarder.route`. A routed event is handed to that forwarder and
/// `emit` returns without waiting; when the forwarder is full or not
/// running, the event is dropped and counted in the forwarder's
/// `dropped_event`. Native telemetry catches callback errors, exits and
/// throws; untrappable termination can still stop the executing process.
/// Custom getters and encoders can raise before dispatch.
pub fn emit(event: Event(m, d), measurements: m, metadata: d) -> Nil {
  let raw_measurements =
    emit.encode(
      event.measurements,
      measurements,
      caller: "sinal.emit",
      event: fn() { event.name },
    )
  let raw_metadata =
    emit.encode(event.metadata, metadata, caller: "sinal.emit", event: fn() {
      event.name
    })
  emit.dispatch(event.name, raw_measurements, raw_metadata)
}

/// Every diagnostic condition that occurred on this node, with its exact
/// total: an emitted value missing from its `fields.enum` list, and an
/// `observe` or `subscription` invocation skipped because a native map did
/// not decode. Each condition logs one warning the first time it occurs for
/// an event name; this function reads the counts of every later one.
/// Reading does not reset them. `sinal/diagnostic` states the limits.
pub fn diagnostics() -> List(diagnostic.Diagnostic) {
  diagnostic.all()
}

/// A registered handler, bound to the process that attached it. Keep it to
/// `detach` the handler before that process exits.
pub opaque type Attachment {
  Attachment(id: Dynamic, token: ffi.Token)
}

/// Why `attach` refused a subscription. The union is closed.
pub type AttachError {
  /// A handler with this `with_id` id is already attached.
  AlreadyExists(id: String)
}

/// Why a handler did not run. The union is closed.
pub type HandlerFailure(e) {
  MalformedMeasurements(FieldError)
  MalformedMetadata(FieldError)
  HandlerReturned(e)
}

/// Why a scope could not detach one of its handlers. The union is closed.
pub type CleanupFailure {
  /// The handler was no longer attached, for example because telemetry
  /// removed it after it failed.
  AlreadyDetached
  /// Detaching raised; `description` is for logs.
  DetachCrashed(description: String)
}

/// A registration that `attach` or `with_subscriptions` installs. Building
/// one installs no handler.
pub opaque type Subscription {
  Subscription(
    id: Option(String),
    label: Option(String),
    names: List(List(Atom)),
    callback: fn(List(Atom), Dynamic, Dynamic) -> Nil,
  )
}

/// Attaches an infallible handler to one event and returns its attachment.
/// The handler belongs to the calling process, as `attach` describes. It
/// runs in the emitting process (or the forwarder's, for a routed event). A
/// native map that does not decode skips that one invocation and reports a
/// `SkippedInvocation` diagnostic (one warning for the event name, then a
/// count in `diagnostics`); the handler stays attached. A handler
/// crash removes it and emits `[sinal, handler, failure]`.
pub fn observe(event: Event(m, d), run: fn(m, d) -> Nil) -> Attachment {
  install_fresh(subscription(event, run), "sinal.observe")
}

/// `observe` with a label that names the handler in `handlers`, as
/// `with_label` describes. The id stays
/// fresh, so labels need not be unique. Native startup or registry failures
/// can still raise.
///
/// ```gleam
/// sinal.observe_labelled(finished, "billing_metrics", fn(duration_ms, route) {
///   record(route, duration_ms)
/// })
/// ```
pub fn observe_labelled(
  event: Event(m, d),
  label: String,
  run: fn(m, d) -> Nil,
) -> Attachment {
  install_fresh(
    subscription(event, run) |> with_label(label),
    "sinal.observe_labelled",
  )
}

fn install_fresh(subscription: Subscription, caller: String) -> Attachment {
  case attach(subscription) {
    Ok(attachment) -> attachment
    Error(error) -> panic as { caller <> ": " <> describe_attach_error(error) }
  }
}

/// Describes an infallible handler of one event. When a native map does
/// not decode, the handler skips that one invocation, stays attached, and
/// reports a `SkippedInvocation` diagnostic that names the event and the
/// `HandlerFailure`: a warning the first time for that event name, and a
/// count of every occurrence that `diagnostics` reads.
pub fn subscription(event: Event(m, d), run: fn(m, d) -> Nil) -> Subscription {
  handler(
    [event],
    fn(_event, measurements, metadata) {
      run(measurements, metadata)
      Ok(Nil)
    },
    fn(event, failure) {
      diagnostic.report(
        diagnostic.SkippedInvocation,
        name: event.name,
        describe: fn() {
          "sinal.observe: skipped one invocation of event "
          <> string.inspect(name(event))
          <> ": "
          <> describe_handler_failure(failure, fn(_) { "" })
        },
      )
    },
  )
}

/// Describes one handler of several same-shaped events. `run` receives the
/// event that fired.
///
/// - When a native map does not decode, `on_failure` receives
///   `MalformedMeasurements` or `MalformedMetadata`, `run` is skipped for
///   that one event, and the handler stays attached.
/// - When `run` returns an error, `on_failure` receives `HandlerReturned`,
///   and Sinal then removes the handler, from every one of its events, and
///   emits `[sinal, handler, failure]`. So does a crash in `run` or in
///   `on_failure`.
///
/// Panics when `events` is empty or names one event twice.
pub fn handler(
  events: List(Event(m, d)),
  run: fn(Event(m, d), m, d) -> Result(Nil, e),
  on_failure: fn(Event(m, d), HandlerFailure(e)) -> Nil,
) -> Subscription {
  case events {
    [] -> panic as "sinal.handler: no events"
    _ -> Nil
  }
  case first_repeated(list.map(events, fn(event) { event.name }), []) {
    Ok(repeated) ->
      panic as {
        "sinal.handler: event "
        <> string.inspect(list.map(repeated, atom.to_string))
        <> " is listed twice"
      }
    Error(Nil) -> Nil
  }
  let names = list.map(events, fn(event) { event.name })
  let callback = fn(name, raw_measurements, raw_metadata) {
    dispatch(name, raw_measurements, raw_metadata, events, run, on_failure)
  }
  Subscription(id: None, label: None, names:, callback:)
}

/// Gives the handler a stable id instead of a fresh one, as `attach`
/// describes: `attach` returns `AlreadyExists` while another live owner
/// holds the id. The id is Sinal's, not a native handler id, so native
/// `:telemetry.detach` cannot remove the handler; `detach` its attachment.
///
/// Panics when `id` is empty.
pub fn with_id(subscription: Subscription, id: String) -> Subscription {
  case id {
    "" -> panic as "sinal.with_id: the handler id is empty"
    _ -> Subscription(..subscription, id: Some(id))
  }
}

/// Names the handler in `handlers`, so an application can tell its
/// handlers apart. The id stays fresh, so a label need not be unique, any
/// string is accepted, and a labelled handler avoids duplicate-id refusal.
/// `with_id` replaces the whole id, so a subscription with both is listed
/// with its `with_id` id and no label.
///
/// The label is for people reading the listing; never build it from
/// unbounded input.
pub fn with_label(subscription: Subscription, label: String) -> Subscription {
  Subscription(..subscription, label: Some(label))
}

/// Installs a subscription until `detach`, or until the calling process
/// exits, whichever comes first. The calling process is the handler's
/// owner: an emit skips the handler once the owner is not alive (a callback
/// already selected in another process can finish), and sinal's janitor
/// removes it when the owner exits for any reason, including an
/// exit signal the owner could not catch.
///
/// `with_id` ids are refused with `AlreadyExists` while another live
/// owner holds them. An id still held by an owner that has exited, as when
/// a supervisor restarts a process that attaches under a stable id, passes
/// to the new owner.
///
/// Attaching runs in the calling process and starts the `sinal` and
/// `telemetry` applications when they are not running. It reserves the id,
/// makes sure each event has its native bridge, then writes the handler to
/// Sinal's table. Only the first attach to an event name calls telemetry's
/// handler table server, to attach the bridge; when that call raises, the
/// attach re-raises, leaving no handler and the id free, and a handler is
/// never installed later for it.
pub fn attach(subscription: Subscription) -> Result(Attachment, AttachError) {
  let Subscription(id:, label:, names:, callback:) = subscription
  let raw_id = case id, label {
    Some(id), _ -> ffi.to_dynamic(id)
    None, Some(label) -> ffi.labelled_handler_id(label)
    None, None -> ffi.unique_handler_id()
  }
  let owner = process.self()
  let token = ffi.new_token()
  case subscribers_attach(raw_id, names, owner, token, callback), id {
    Ok(Nil), _ -> {
      janitor.watch_owner(owner)
      Ok(Attachment(raw_id, token))
    }
    Error(Nil), Some(id) -> Error(AlreadyExists(id))
    Error(Nil), None -> panic as "sinal.attach: a fresh handler id was taken"
  }
}

/// Installs every subscription, in list order, and returns their
/// attachments in that order. Each is `attach`ed: it belongs to the calling
/// process and stays until `detach` or until that process exits. It is
/// for a group that a long-lived process installs once while it starts,
/// for example one handler per event of a library.
///
/// The group is all or nothing. When an attach is refused, the earlier
/// subscriptions are detached and the error names the failing index and
/// any detach that failed, as `with_subscriptions` reports it. When an
/// attach raises, the earlier subscriptions are detached and the exception
/// is re-raised.
pub fn attach_all(
  subscriptions: List(Subscription),
) -> Result(List(Attachment), SubscriptionScopeError) {
  attach_each(subscriptions, 0, [], [])
}

fn attach_each(
  subscriptions: List(Subscription),
  index: Int,
  cleanups: List(#(Int, fn() -> Result(Nil, Nil))),
  attachments: List(Attachment),
) -> Result(List(Attachment), SubscriptionScopeError) {
  case subscriptions {
    [] -> Ok(list.reverse(attachments))
    [subscription, ..rest] ->
      case ffi_acquire_subscription(fn() { attach(subscription) }) {
        Acquired(Ok(attachment)) ->
          attach_each(
            rest,
            index + 1,
            [#(index, fn() { detach(attachment) }), ..cleanups],
            [attachment, ..attachments],
          )
        Acquired(Error(error)) ->
          Error(SubscriptionAttachFailed(
            index,
            error,
            cleanup_subscriptions(cleanups),
          ))
        AcquisitionRaised(exception) ->
          cleanup_and_reraise(cleanups, fn(_) { Nil }, exception)
      }
  }
}

/// Removes a handler. Any process can detach it, not only its owner.
/// Returns `Error(Nil)` when its registration is not attached: it was
/// detached before, Sinal removed it after it failed, or its owner exited.
/// An attachment names one registration, so it never detaches a later
/// registration that reuses its id. Detaching deletes the handler from
/// Sinal's table in the calling process; when two processes detach one
/// attachment at once, one gets `Ok(Nil)`.
pub fn detach(attachment: Attachment) -> Result(Nil, Nil) {
  subscribers_detach(attachment.id, attachment.token)
}

@external(erlang, "sinal_subscribers_ffi", "attach")
fn subscribers_attach(
  id: Dynamic,
  names: List(List(Atom)),
  owner: Pid,
  token: ffi.Token,
  callback: fn(List(Atom), Dynamic, Dynamic) -> Nil,
) -> Result(Nil, Nil)

@external(erlang, "sinal_subscribers_ffi", "detach")
fn subscribers_detach(id: Dynamic, token: ffi.Token) -> Result(Nil, Nil)

/// One subscription that `handlers` lists.
pub type Handler {
  Handler(
    /// How the subscription is named.
    name: HandlerName,
    /// The events it observes, in the order the subscription lists them.
    events: List(List(String)),
    /// The process that attached it.
    owner: Pid,
  )
}

/// How a listed subscription is named. The union is closed.
pub type HandlerName {
  /// The `with_id` id.
  StableId(String)
  /// The `with_label` label of a subscription without a `with_id` id.
  Labelled(String)
  /// Neither: a fresh id that `with_id` and `with_label` did not name.
  Anonymous
}

/// Every subscription attached on this node, in no particular order.
/// Subscriptions live in Sinal's own table, so native
/// `:telemetry.list_handlers/1` lists one `{sinal_bridge, EventName}`
/// handler per event name instead. A subscription whose owner has exited
/// can be listed until the janitor removes it, but it no longer runs.
pub fn handlers() -> List(Handler) {
  subscribers_listing()
}

@external(erlang, "sinal_subscribers_ffi", "listing")
fn subscribers_listing() -> List(Handler)

/// A group of subscriptions for `with_subscriptions`.
pub opaque type SubscriptionPlan {
  SubscriptionPlan(
    entries: List(Subscription),
    exception_cleanup_reporter: fn(SubscriptionCleanupFailure) -> Nil,
  )
}

/// A cleanup failure of the subscription at zero-based `index`.
pub type SubscriptionCleanupFailure {
  SubscriptionCleanupFailure(index: Int, failure: CleanupFailure)
}

/// `with_subscriptions` or `attach_all` could not attach the subscription
/// at `index`. Scoped work did not run, and earlier subscriptions received
/// cleanup attempts.
pub type SubscriptionScopeError {
  SubscriptionAttachFailed(
    index: Int,
    error: AttachError,
    rollback_failures: List(SubscriptionCleanupFailure),
  )
}

/// The work's result and the handlers that did not detach cleanly. Read it
/// by label; sinal may add fields.
pub type SubscriptionCompletion(a) {
  SubscriptionCompletion(
    work_result: a,
    cleanup_failures: List(SubscriptionCleanupFailure),
  )
}

/// Plans a scope over `entries`, attached in list order and detached in
/// reverse order.
pub fn subscriptions(entries: List(Subscription)) -> SubscriptionPlan {
  SubscriptionPlan(entries, fn(_) { Nil })
}

/// Reports cleanup failures that happen while the work's exception is
/// being re-raised; such failures cannot be returned. The default reporter
/// does nothing. A reporter that crashes does not mask the work's
/// exception.
pub fn with_exception_cleanup_reporter(
  plan: SubscriptionPlan,
  reporter: fn(SubscriptionCleanupFailure) -> Nil,
) -> SubscriptionPlan {
  SubscriptionPlan(..plan, exception_cleanup_reporter: reporter)
}

/// Attaches the plan's subscriptions in order, runs `work`, and attempts
/// to detach them in reverse order.
///
/// - When an attach is refused, `work` does not run, earlier subscriptions
///   receive cleanup attempts, and the error names the failing index and
///   any rollback failures.
/// - When `work` raises a catchable error, exit or throw, every acquired
///   subscription receives a cleanup attempt and the exception is re-raised
///   with its class, reason and stacktrace.
/// - Attaching is not atomic: a concurrent emitter can see a partial set.
///   Detaching does not wait for a handler already running in another
///   process.
/// - The handlers belong to the calling process, as `attach` describes.
///   When an exit signal terminates it before the scope's own cleanup runs
///   (a linked process exiting, a supervisor shutdown, a `kill`), the
///   janitor detaches them.
pub fn with_subscriptions(
  plan: SubscriptionPlan,
  work: fn() -> a,
) -> Result(SubscriptionCompletion(a), SubscriptionScopeError) {
  case
    acquire_subscriptions(plan.entries, 0, [], plan.exception_cleanup_reporter)
  {
    Ok(cleanups) ->
      Ok(ffi_with_subscription_scope(
        work,
        cleanups,
        plan.exception_cleanup_reporter,
      ))
    Error(error) -> Error(error)
  }
}

/// Describes an attach failure for logs.
pub fn describe_attach_error(error: AttachError) -> String {
  case error {
    AlreadyExists(id) ->
      "a handler with id " <> string.inspect(id) <> " is already attached"
  }
}

/// Describes a handler failure for logs, with `describe` for the handler's
/// own error.
pub fn describe_handler_failure(
  failure: HandlerFailure(e),
  describe: fn(e) -> String,
) -> String {
  case failure {
    MalformedMeasurements(error) ->
      "malformed measurements: " <> fields.describe_error(error)
    MalformedMetadata(error) ->
      "malformed metadata: " <> fields.describe_error(error)
    HandlerReturned(error) ->
      "the handler returned an error: " <> describe(error)
  }
}

/// Describes a cleanup failure for logs.
pub fn describe_cleanup_failure(failure: CleanupFailure) -> String {
  case failure {
    AlreadyDetached -> "the handler was already detached"
    DetachCrashed(description) -> "detaching crashed: " <> description
  }
}

/// Describes a scope failure for logs.
pub fn describe_scope_error(error: SubscriptionScopeError) -> String {
  let SubscriptionAttachFailed(index:, error:, rollback_failures:) = error
  let rollback = case rollback_failures {
    [] -> ""
    failures ->
      "; rollback failed for "
      <> string.join(
        list.map(failures, fn(failure) {
          "subscription "
          <> int.to_string(failure.index)
          <> " ("
          <> describe_cleanup_failure(failure.failure)
          <> ")"
        }),
        ", ",
      )
  }
  "subscription "
  <> int.to_string(index)
  <> " did not attach: "
  <> describe_attach_error(error)
  <> rollback
}

fn name_atoms(name: List(String), caller: String) -> List(Atom) {
  case name {
    [] -> panic as { caller <> ": the event name is empty" }
    _ ->
      list.map(name, fn(segment) {
        grammar.to_atom(segment, caller:, what: "name segment")
      })
  }
}

fn first_repeated(
  names: List(List(Atom)),
  seen: List(List(Atom)),
) -> Result(List(Atom), Nil) {
  case names {
    [] -> Error(Nil)
    [name, ..rest] ->
      case list.contains(seen, name) {
        True -> Ok(name)
        False -> first_repeated(rest, [name, ..seen])
      }
  }
}

fn dispatch(
  event_name: List(Atom),
  raw_measurements: Dynamic,
  raw_metadata: Dynamic,
  events: List(Event(m, d)),
  run: fn(Event(m, d), m, d) -> Result(Nil, e),
  on_failure: fn(Event(m, d), HandlerFailure(e)) -> Nil,
) -> Nil {
  case list.find(events, fn(event) { event.name == event_name }) {
    Error(Nil) -> ffi.raise_callback_failure("unrecognized_event_descriptor")
    Ok(event) ->
      // A decode failure skips this one invocation. Raising would make
      // telemetry detach the handler for good, losing every later event.
      case fields.decode(event.measurements, raw_measurements) {
        Error(error) -> on_failure(event, MalformedMeasurements(error))
        Ok(measurements) ->
          case fields.decode(event.metadata, raw_metadata) {
            Error(error) -> on_failure(event, MalformedMetadata(error))
            Ok(metadata) ->
              case run(event, measurements, metadata) {
                Ok(Nil) -> Nil
                Error(error) -> {
                  on_failure(event, HandlerReturned(error))
                  ffi.raise_callback_failure("handler_returned_error")
                }
              }
          }
      }
  }
}

type BeamException

type Acquisition(a) {
  Acquired(a)
  AcquisitionRaised(BeamException)
}

@external(erlang, "sinal_scope_ffi", "acquire_subscription")
fn ffi_acquire_subscription(
  acquire: fn() -> Result(Attachment, AttachError),
) -> Acquisition(Result(Attachment, AttachError))

@external(erlang, "sinal_scope_ffi", "cleanup_and_reraise")
fn cleanup_and_reraise(
  cleanups: List(#(Int, fn() -> Result(Nil, Nil))),
  on_cleanup_failure: fn(SubscriptionCleanupFailure) -> Nil,
  exception: BeamException,
) -> a

@external(erlang, "sinal_scope_ffi", "cleanup_subscriptions")
fn cleanup_subscriptions(
  cleanups: List(#(Int, fn() -> Result(Nil, Nil))),
) -> List(SubscriptionCleanupFailure)

@external(erlang, "sinal_scope_ffi", "with_subscription_scope")
fn ffi_with_subscription_scope(
  work: fn() -> a,
  cleanups: List(#(Int, fn() -> Result(Nil, Nil))),
  on_cleanup_failure: fn(SubscriptionCleanupFailure) -> Nil,
) -> SubscriptionCompletion(a)

fn acquire_subscriptions(
  subscriptions: List(Subscription),
  index: Int,
  cleanups: List(#(Int, fn() -> Result(Nil, Nil))),
  on_exception_cleanup_failure: fn(SubscriptionCleanupFailure) -> Nil,
) -> Result(List(#(Int, fn() -> Result(Nil, Nil))), SubscriptionScopeError) {
  case subscriptions {
    [] -> Ok(cleanups)
    [subscription, ..rest] ->
      case ffi_acquire_subscription(fn() { attach(subscription) }) {
        Acquired(Ok(attachment)) ->
          acquire_subscriptions(
            rest,
            index + 1,
            [#(index, fn() { detach(attachment) }), ..cleanups],
            on_exception_cleanup_failure,
          )
        Acquired(Error(error)) ->
          Error(SubscriptionAttachFailed(
            index,
            error,
            cleanup_subscriptions(cleanups),
          ))
        AcquisitionRaised(exception) ->
          cleanup_and_reraise(cleanups, on_exception_cleanup_failure, exception)
      }
  }
}
