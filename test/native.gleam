//// Native telemetry handlers, attached the way another library attaches
//// them, for tests that listen beside Sinal.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}

/// Attaches `callback` under `id` to `events` with `telemetry:attach_many`.
@external(erlang, "subscriber_table_test_ffi", "native_attach")
pub fn attach(
  id: Dynamic,
  events: List(List(Atom)),
  callback: fn(List(Atom), Dynamic, Dynamic) -> Nil,
) -> Result(Nil, Nil)

@external(erlang, "subscriber_table_test_ffi", "native_detach")
pub fn detach(id: Dynamic) -> Result(Nil, Nil)
