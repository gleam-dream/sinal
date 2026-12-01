import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}

@external(erlang, "sinal_ffi", "identity")
pub fn to_dynamic(value: a) -> Dynamic

/// True while this process runs `decoding`.
@external(erlang, "sinal_ffi", "is_decoding")
pub fn is_decoding() -> Bool

/// Runs `decode` with `is_decoding` true, and restores it afterwards.
@external(erlang, "sinal_ffi", "decoding")
pub fn decoding(decode: fn() -> a) -> a

@external(erlang, "sinal_ffi", "empty_map")
pub fn empty_map() -> Dynamic

@external(erlang, "sinal_ffi", "map_put")
pub fn map_put(map: Dynamic, key: Atom, value: Dynamic) -> Dynamic

pub type Lookup {
  NotAMap
  Absent
  Present(Dynamic)
}

@external(erlang, "sinal_ffi", "map_lookup")
pub fn map_lookup(map: Dynamic, key: Atom) -> Lookup

@external(erlang, "sinal_ffi", "is_native_map")
pub fn is_map(term: Dynamic) -> Bool

/// True for the native BEAM markers a foreign producer may use in place of
/// omitting an optional field: the atoms `nil` and `undefined`.
@external(erlang, "sinal_ffi", "is_missing_marker")
pub fn is_missing_marker(term: Dynamic) -> Bool

/// Names one registration: every attach gets a fresh token, so a handle
/// to an earlier registration under the same id does not match a later one.
pub type Token

@external(erlang, "sinal_ffi", "new_token")
pub fn new_token() -> Token

@external(erlang, "sinal_ffi", "telemetry_execute")
pub fn telemetry_execute(
  event_name: List(Atom),
  measurements: Dynamic,
  metadata: Dynamic,
) -> Nil

@external(erlang, "sinal_ffi", "raise_callback_failure")
pub fn raise_callback_failure(reason: String) -> a

/// Runs `span_fun` as native `telemetry:span/3` does, with the same
/// clocks, context and re-raise, but hands each of the start, stop and
/// exception occurrences to `dispatch` instead of executing it in place.
@external(erlang, "sinal_ffi", "span")
pub fn span(
  event_prefix: List(Atom),
  start_metadata: Dynamic,
  span_fun: fn() -> #(a, Dynamic, Dynamic),
  dispatch: fn(List(Atom), Dynamic, Dynamic) -> Nil,
) -> a

/// A handler id no other sinal registration uses: `{sinal_handler, N}`.
@external(erlang, "sinal_ffi", "unique_handler_id")
pub fn unique_handler_id() -> Dynamic

/// A handler id no other sinal registration uses, naming `label`:
/// `{sinal_handler, Label, N}`.
@external(erlang, "sinal_ffi", "labelled_handler_id")
pub fn labelled_handler_id(label: String) -> Dynamic

/// Logs `message` at warning level from the calling process, in the
/// `[sinal]` logger domain.
@external(erlang, "sinal_ffi", "log_warning")
pub fn log_warning(message: String) -> Nil
