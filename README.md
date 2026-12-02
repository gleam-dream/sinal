# Sinal

> **Sinal 0.3.0 is a breaking release for native `:telemetry` callers.** Read the [migration guide](https://github.com/gleam-dream/sinal/blob/main/docs/MIGRATION.md) before you upgrade from 0.2. The Gleam API only gains `sinal.handlers`.
>
> - `:telemetry.list_handlers/1` shows one Sinal bridge per event; list subscriptions with `sinal.handlers()`.
> - A `with_id` id is not a native handler id: `:telemetry.detach/1` cannot detach the Sinal subscription, and removes a native handler that uses the same id if there is one. Detach with `sinal.detach`.
> - A failing handler is reported as `[sinal, handler, failure]`, not `[telemetry, handler, failure]`.
> - Depend on `sinal >= 0.3.0 and < 0.4.0`.

[![CI](https://github.com/gleam-dream/sinal/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/gleam-dream/sinal/actions/workflows/ci.yml)
[![sinal on Hex](https://img.shields.io/hexpm/v/sinal?label=Hex%3A%20sinal)](https://hex.pm/packages/sinal)
[![Gleam](https://img.shields.io/badge/Gleam-FFAFF3?logo=gleam&logoColor=000000)](https://gleam.run/)

Sinal gives Gleam applications typed events and observers on Erlang/BEAM. Measurements and metadata remain Gleam values in application code and become ordinary names and maps for native Erlang and Elixir `:telemetry` handlers.

Install Sinal from Hex:

```sh
gleam add sinal
```

Sinal requires Gleam 1.18 or newer and `telemetry` 1.4.2 through the 1.x series. It supports the Erlang target. Commit `gleam.toml` and `manifest.toml` to retain the resolved versions.

## When to use it

Use Sinal to report typed facts through BEAM's shared telemetry registry: service instrumentation, typed observers for metrics or logging adapters, spans around local work, and correlation values between application layers. Applications can route selected events through a supervised forwarder when callbacks would slow producers.

Sinal does not provide an exporter, metric aggregation, durable delivery, remote trace propagation, or business workflow and authorization control. Applications and adapters own those responsibilities.

## Capabilities

- Define events with typed measurements and metadata.
- Encode and decode primitive, custom, optional, enum, and record fields.
- Attach typed observers or fallible handlers to one or more events, with labels and stable handler IDs.
- Scope a group of subscriptions around work and inspect cleanup failures.
- Bind every handler to the process that attaches it: when that process exits, for any reason, Sinal detaches the handler.
- Attach a group of long-lived handlers all or nothing, and keep the most recent observations in a supervised, bounded in-memory collector for tests and small applications.
- Instrument work with native start, stop, and exception span events.
- Carry bounded correlation values in optional or required metadata fields.
- Route event-name prefixes to an optional supervised, bounded forwarder.

## Define, observe, and emit

Import `sinal` and `sinal/fields`, then define an event once and share it
between producers and observers:

<!-- prettier-ignore-start -->

<!-- snips: examples/usage/src/usage/observe.gleam#observe-request -->
```gleam
pub fn observe_request_example() {
  let finished =
    sinal.event(
      ["request", "finished"],
      fields.int("duration_ms"),
      fields.string("route"),
    )
  let attachment =
    sinal.observe(finished, fn(_duration_ms, _route) {
      // Runs in the emitting process, before `emit` returns.
      Nil
    })
  sinal.emit(finished, 42, "/users")
  let assert Ok(Nil) = sinal.detach(attachment)
}

```

<!-- prettier-ignore-end -->

`Event(measurements, metadata)` pairs the native event name with two `Fields` codecs. Record codecs use named field bindings and explicit getters. See the [record and enum example](examples/usage/src/usage/records.gleam) for the compiled round-trip check.

## Handler ownership

A handler belongs to the process that attaches it. When that process exits, for any reason, Sinal's own OTP application detaches the handler, so a crashed or killed process leaves nothing behind. Attach a handler that must live as long as the application from a long-lived supervised process, for example while an actor starts:

<!-- prettier-ignore-start -->

<!-- snips: examples/usage/src/usage/owned.gleam#owned-handler -->
```gleam
pub fn start_request_counter(
  finished: sinal.Event(Int, String),
) -> Result(actor.Started(process.Subject(Message)), actor.StartError) {
  actor.new_with_initialiser(1000, fn(subject) {
    // The actor's process owns the handler.
    let _attachment =
      sinal.observe(finished, fn(_duration_ms, _route) {
        process.send(subject, Seen)
      })
    actor.initialised(0)
    |> actor.returning(subject)
    |> Ok
  })
  |> actor.on_message(fn(count, message) {
    case message {
      Seen -> actor.continue(count + 1)
      Count(reply) -> {
        process.send(reply, count)
        actor.continue(count)
      }
    }
  })
  |> actor.start
}

```

<!-- prettier-ignore-end -->

## How dispatch works

The event definition and codecs allocate no process. Sinal keeps subscriptions in its own table and attaches one native bridge handler per event name. Sinal encodes values as native maps, native telemetry runs the event's bridge, and the bridge invokes the subscribers whose owners are alive. Unrouted callbacks run inline; prefix routing hands an occurrence to the chosen forwarder before the forwarder invokes handlers. Erlang and Elixir code still emits and observes the same names and maps; `sinal.handlers()` lists Sinal's subscriptions.

```mermaid
flowchart LR
    P[Producer] --> E{emit}
    E -->|unrouted| N1[Native :telemetry<br/>event's bridge]
    N1 --> H1[Typed handlers<br/>producer process]
    E -->|routed prefix| F[Supervised bounded forwarder]
    F --> N2[Native :telemetry<br/>event's bridge]
    N2 --> H2[Typed handlers<br/>forwarder process]
```

Applications supervise and configure forwarders at startup. This excerpt from the
[forwarding example](examples/usage/src/usage/forwarding.gleam) uses
`gleam/erlang/process`, `gleam/otp/static_supervisor`, and `sinal/forwarder` to route
a library's event prefix:

<!-- prettier-ignore-start -->

<!-- snips: examples/usage/src/usage/forwarding.gleam#forward-library -->
```gleam
pub fn isolate_library(name: process.Name(forwarder.Message)) -> Nil {
  let observations = forwarder.new(name)
  let assert Ok(_) =
    static_supervisor.new(static_supervisor.OneForOne)
    |> static_supervisor.add(forwarder.supervised(observations))
    |> static_supervisor.start
  // Every `sinal.emit` of an event named `my_library..` now returns as soon
  // as the event is handed to the forwarder.
  forwarder.route(["my_library"], observations)
}

```

<!-- prettier-ignore-end -->

## Operational limits

- Event-name segments, field keys, and route prefixes become permanent BEAM atoms. Keep them in source code; never build them from request or user input.
- Without a route, observers run synchronously in the emitting process and can delay it. A malformed native map skips one callback and reports a typed failure. Sinal's own reports of that, and of an emitted enum value its list does not name, are coalesced per event name: one warning on the first occurrence, then an exact count that `sinal.diagnostics()` reads on demand ([limits](src/sinal/diagnostic.gleam)); a fallible handler that returns an error or raises is removed and reported as `[sinal, handler, failure]`.
- A handler belongs to the process that attaches it. Once that process has exited, an emit no longer selects the handler, though a callback already selected in another process can finish, and Sinal's own OTP application runs a janitor that removes it. Attach long-lived handlers from a long-lived supervised process, never from a process that returns once setup is done.
- Attaching to an event that already has a subscriber touches only Sinal's table. The first attach to an event name attaches its native bridge, a call to telemetry's handler table server that can raise after 5 s; it then leaves no handler, and a retry attaches.
- Attach starts the `telemetry` application when it is not running. Do not stop `telemetry` yourself: it holds every native handler on the node. Sinal's sweep restores its own bridges, but handlers other libraries attached with native `:telemetry.attach` are lost until they attach again.
- Forwarding is best effort. Its default capacity is 1,024 events, queued plus executing. A full or unavailable forwarder drops and counts an event; it does not retry, fall back to inline execution, or provide a delivery receipt. Pending events can be lost at shutdown.
- The [collector](src/sinal/collector.gleam) keeps the newest 1,024 entries by default and overwrites the oldest. It is a diagnostic aid: it bounds entry count and not entry size, starts empty after a restart, and exports nothing.
- Forwarded handlers run in the forwarder process, without the producer's process-local context. Spans are timed in the producer, and their start, stop and exception events follow routes like every other event.

## Examples and reference

The [compiled usage examples](examples/usage/README.md) cover handlers, scopes, spans, collection, correlation, and forwarding. See the API docs for [events and subscriptions](src/sinal.gleam), [field codecs](src/sinal/fields.gleam), [correlation](src/sinal/correlation.gleam), [spans](src/sinal/span.gleam), [collection](src/sinal/collector.gleam), and [forwarding](src/sinal/forwarder.gleam). The [design](docs/design/design-layer.pdf) documents ownership and contracts; [benchmark notes](docs/BENCHMARKS.md) record dated local runs and their limits.
