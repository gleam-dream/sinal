import gleam/dynamic
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/erlang/process
import gleam/int
import gleam/io
import gleam/list
import sinal
import sinal/fields
import sinal/forwarder
import sinal/span

@external(erlang, "scope_test_ffi", "get_otp_release")
fn get_otp_release() -> String

@external(erlang, "scope_test_ffi", "monotonic_nanos")
fn monotonic_nanos() -> Int

fn loop_n(n: Int, action: fn(Int) -> Nil) -> Nil {
  case n <= 0 {
    True -> Nil
    False -> {
      action(n)
      loop_n(n - 1, action)
    }
  }
}

pub fn main() {
  let otp = get_otp_release()
  io.println(
    "================================================================================",
  )
  io.println("Sinal Baseline Microbenchmarks")
  io.println("Erlang/OTP Release: " <> otp)
  io.println("Target: BEAM Native (direct :telemetry binding)")
  io.println(
    "================================================================================",
  )

  bench_zero_handler()
  bench_single_handler()
  bench_codec()
  bench_span()
  bench_unrouted()
  bench_unlisted_enum()
  bench_fanout()
  bench_concurrent()
  bench_attach_detach()

  io.println(
    "================================================================================",
  )
  io.println("Baseline benchmarks complete.")
}

fn bench_zero_handler() {
  let val_field = fields.field("value", dynamic.int, decode.int)
  let ev = sinal.event(["bench", "zero_handler"], val_field, fields.empty())

  let warmup = 10_000
  let samples = 50_000

  loop_n(warmup, fn(i) { sinal.emit(ev, i, Nil) })

  let start_t = monotonic_nanos()
  loop_n(samples, fn(i) { sinal.emit(ev, i, Nil) })
  let end_t = monotonic_nanos()

  let total_nanos = end_t - start_t
  let ns_per_op = total_nanos / samples
  let ops_per_sec = case total_nanos > 0 {
    True -> { samples * 1_000_000_000 } / total_nanos
    False -> 0
  }

  io.println("1. Zero-handler emission (sinal.emit with no attached handlers):")
  io.println(
    "   Samples:    "
    <> int.to_string(samples)
    <> " iterations (warmup: "
    <> int.to_string(warmup)
    <> ")",
  )
  io.println(
    "   Total time: " <> int.to_string(total_nanos / 1_000_000) <> " ms",
  )
  io.println("   Latency:    " <> int.to_string(ns_per_op) <> " ns/op")
  io.println("   Throughput: " <> int.to_string(ops_per_sec) <> " ops/sec\n")
}

fn bench_single_handler() {
  let val_field = fields.field("value", dynamic.int, decode.int)
  let ev = sinal.event(["bench", "single_handler"], val_field, fields.empty())
  let att = sinal.observe(ev, fn(_val: Int, _meta) { Nil })

  let warmup = 10_000
  let samples = 50_000

  loop_n(warmup, fn(i) { sinal.emit(ev, i, Nil) })

  let start_t = monotonic_nanos()
  loop_n(samples, fn(i) { sinal.emit(ev, i, Nil) })
  let end_t = monotonic_nanos()

  let total_nanos = end_t - start_t
  let ns_per_op = total_nanos / samples
  let ops_per_sec = case total_nanos > 0 {
    True -> { samples * 1_000_000_000 } / total_nanos
    False -> 0
  }

  let _ = sinal.detach(att)

  io.println(
    "2. Synchronous emission with 1 typed handler (sinal.emit + decode):",
  )
  io.println(
    "   Samples:    "
    <> int.to_string(samples)
    <> " iterations (warmup: "
    <> int.to_string(warmup)
    <> ")",
  )
  io.println(
    "   Total time: " <> int.to_string(total_nanos / 1_000_000) <> " ms",
  )
  io.println("   Latency:    " <> int.to_string(ns_per_op) <> " ns/op")
  io.println("   Throughput: " <> int.to_string(ops_per_sec) <> " ops/sec\n")
}

fn bench_codec() {
  let pair_codec = {
    use user_id <- fields.include(fields.int("user_id"), get: fn(p) { p.0 })
    use active <- fields.include(fields.bool("active"), get: fn(p) { p.1 })
    fields.success(#(user_id, active))
  }

  let warmup = 10_000
  let samples = 50_000

  loop_n(warmup, fn(i) {
    let encoded = fields.encode(pair_codec, #(i, True))
    let assert Ok(_) = fields.decode(pair_codec, encoded)
    Nil
  })

  let start_t = monotonic_nanos()
  loop_n(samples, fn(i) {
    let encoded = fields.encode(pair_codec, #(i, True))
    let assert Ok(_) = fields.decode(pair_codec, encoded)
    Nil
  })
  let end_t = monotonic_nanos()

  let total_nanos = end_t - start_t
  let ns_per_op = total_nanos / samples
  let ops_per_sec = case total_nanos > 0 {
    True -> { samples * 1_000_000_000 } / total_nanos
    False -> 0
  }

  io.println(
    "3. Pure typed field encoding + decoding (fields.encode + decode):",
  )
  io.println(
    "   Samples:    "
    <> int.to_string(samples)
    <> " iterations (warmup: "
    <> int.to_string(warmup)
    <> ")",
  )
  io.println(
    "   Total time: " <> int.to_string(total_nanos / 1_000_000) <> " ms",
  )
  io.println("   Latency:    " <> int.to_string(ns_per_op) <> " ns/op")
  io.println("   Throughput: " <> int.to_string(ops_per_sec) <> " ops/sec\n")
}

pub type BenchSpanMeta {
  BenchSpanMeta(op: String)
}

fn bench_span() {
  let op_field =
    fields.field(
      "op",
      fn(m: BenchSpanMeta) { dynamic.string(m.op) },
      decode.string |> decode.map(BenchSpanMeta),
    )
  let sp =
    span.define(
      ["bench", "span"],
      start_metadata: op_field,
      stop_measurements: fields.empty(),
      stop_metadata: op_field,
    )

  let warmup = 5000
  let samples = 20_000

  loop_n(warmup, fn(_) {
    let _ =
      span.run(sp, BenchSpanMeta("query"), fn() {
        span.Completion(Ok(1), Nil, BenchSpanMeta("query_done"))
      })
    Nil
  })

  let start_t = monotonic_nanos()
  loop_n(samples, fn(_) {
    let _ =
      span.run(sp, BenchSpanMeta("query"), fn() {
        span.Completion(Ok(1), Nil, BenchSpanMeta("query_done"))
      })
    Nil
  })
  let end_t = monotonic_nanos()

  let total_nanos = end_t - start_t
  let ns_per_op = total_nanos / samples
  let ops_per_sec = case total_nanos > 0 {
    True -> { samples * 1_000_000_000 } / total_nanos
    False -> 0
  }

  io.println("4. Native span execution (span.run with start + stop events):")
  io.println(
    "   Samples:    "
    <> int.to_string(samples)
    <> " iterations (warmup: "
    <> int.to_string(warmup)
    <> ")",
  )
  io.println(
    "   Total time: " <> int.to_string(total_nanos / 1_000_000) <> " ms",
  )
  io.println("   Latency:    " <> int.to_string(ns_per_op) <> " ns/op")
  io.println("   Throughput: " <> int.to_string(ops_per_sec) <> " ops/sec\n")
}

fn bench_unrouted() {
  let ev =
    sinal.event(
      ["bench", "unrouted", "event"],
      fields.int("value"),
      fields.empty(),
    )

  let warmup = 10_000
  let samples = 50_000

  loop_n(warmup, fn(i) { sinal.emit(ev, i, Nil) })

  let start_t = monotonic_nanos()
  loop_n(samples, fn(i) { sinal.emit(ev, i, Nil) })
  let no_routes_nanos = monotonic_nanos() - start_t

  // A route on another prefix makes every emit scan the route list.
  let other = forwarder.new(process.new_name("bench_other_forwarder"))
  forwarder.route(["bench_other"], other)
  let routed_start = monotonic_nanos()
  loop_n(samples, fn(i) { sinal.emit(ev, i, Nil) })
  let other_route_nanos = monotonic_nanos() - routed_start
  forwarder.unroute(["bench_other"])

  io.println(
    "5. Route lookup (sinal.emit, three-segment name, no handlers, not routed):",
  )
  io.println(
    "   Samples:    "
    <> int.to_string(samples)
    <> " iterations (warmup: "
    <> int.to_string(warmup)
    <> ")",
  )
  io.println(
    "   Latency:    "
    <> int.to_string(no_routes_nanos / samples)
    <> " ns/op with no routes, "
    <> int.to_string(other_route_nanos / samples)
    <> " ns/op with one route on another prefix\n",
  )
}

type BenchOutcome {
  BenchListed
  BenchUnlisted
}

/// Every emit of a value that its `fields.enum` list does not name takes
/// the diagnostic path. The listed loop is the same emit without it.
fn bench_unlisted_enum() {
  let outcome =
    fields.enum("outcome", [BenchListed], fn(outcome) {
      case outcome {
        BenchListed -> "listed"
        BenchUnlisted -> "unlisted"
      }
    })
  let ev = sinal.event(["bench", "unlisted_enum"], fields.empty(), outcome)

  let warmup = 10_000
  let samples = 20_000

  loop_n(warmup, fn(_) { sinal.emit(ev, Nil, BenchListed) })

  let start_t = monotonic_nanos()
  loop_n(samples, fn(_) { sinal.emit(ev, Nil, BenchListed) })
  let listed_nanos = monotonic_nanos() - start_t

  let unlisted_start = monotonic_nanos()
  loop_n(samples, fn(_) { sinal.emit(ev, Nil, BenchUnlisted) })
  let unlisted_nanos = monotonic_nanos() - unlisted_start

  io.println(
    "6. Diagnostic path (sinal.emit of an enum value, no handlers, default logger):",
  )
  io.println(
    "   Samples:    "
    <> int.to_string(samples)
    <> " iterations (warmup: "
    <> int.to_string(warmup)
    <> ")",
  )
  io.println(
    "   Latency:    "
    <> int.to_string(listed_nanos / samples)
    <> " ns/op for a listed value, "
    <> int.to_string(unlisted_nanos / samples)
    <> " ns/op for an unlisted value\n",
  )
}

@external(erlang, "subscriber_table_test_ffi", "attach_native_noops")
fn attach_native_noops(name: List(String), count: Int) -> Nil

@external(erlang, "subscriber_table_test_ffi", "detach_native_noops")
fn detach_native_noops(name: List(String), count: Int) -> Nil

@external(erlang, "subscriber_table_test_ffi", "emit_native")
fn emit_native(name: List(atom.Atom)) -> Nil

@external(erlang, "subscriber_table_test_ffi", "concurrent_emits")
fn concurrent_emits(emit: fn() -> Nil, duration_ms: Int) -> #(Int, Int)

fn time_loop(samples: Int, action: fn(Int) -> Nil) -> Int {
  loop_n(samples / 5, action)
  let start_t = monotonic_nanos()
  loop_n(samples, action)
  { monotonic_nanos() - start_t } / samples
}

// Emission to K typed no-op subscribers of one event, beside K raw native
// no-op handlers of another event emitted with `telemetry:execute`.
fn bench_fanout() {
  io.println(
    "7. Fan-out: emit to K typed sinal subscribers vs K raw native handlers:",
  )
  list.each([1, 10, 100], fn(k) {
    let suffix = int.to_string(k)
    let name = ["bench", "fanout_" <> suffix]
    let native_name = ["bench", "native_fanout_" <> suffix]
    let ev = sinal.event(name, fields.int("value"), fields.empty())
    let attachments =
      list.map(list.repeat(Nil, k), fn(_) {
        sinal.observe(ev, fn(_, _) { Nil })
      })
    attach_native_noops(native_name, k)
    let samples = 200_000 / k
    let sinal_ns = time_loop(samples, fn(i) { sinal.emit(ev, i, Nil) })
    let native_atoms = list.map(native_name, atom.create)
    let native_ns = time_loop(samples, fn(_) { emit_native(native_atoms) })
    list.each(attachments, fn(attachment) {
      let _ = sinal.detach(attachment)
      Nil
    })
    detach_native_noops(native_name, k)
    io.println(
      "   K="
      <> suffix
      <> ": sinal "
      <> int.to_string(sinal_ns)
      <> " ns/op, raw native "
      <> int.to_string(native_ns)
      <> " ns/op ("
      <> int.to_string(samples)
      <> " iterations)",
    )
  })
  io.println("")
}

// One emitter per scheduler emits for 500 ms to 10 typed subscribers.
fn bench_concurrent() {
  let name = ["bench", "concurrent"]
  let ev = sinal.event(name, fields.int("value"), fields.empty())
  let attachments =
    list.map(list.repeat(Nil, 10), fn(_) { sinal.observe(ev, fn(_, _) { Nil }) })
  let #(emitters, emits) =
    concurrent_emits(fn() { sinal.emit(ev, 1, Nil) }, 500)
  list.each(attachments, fn(attachment) {
    let _ = sinal.detach(attachment)
    Nil
  })
  io.println(
    "8. Concurrent emission to 10 typed subscribers, one emitter per scheduler:",
  )
  io.println(
    "   Emitters:   "
    <> int.to_string(emitters)
    <> ", 500 ms\n   Throughput: "
    <> int.to_string(emits * 2)
    <> " emits/sec\n",
  )
}

// One process attaches and detaches a typed subscriber of an event that
// already has another subscriber.
fn bench_attach_detach() {
  let ev = sinal.event(["bench", "churn"], fields.int("value"), fields.empty())
  let keep = sinal.observe(ev, fn(_, _) { Nil })
  let ns =
    time_loop(10_000, fn(_) {
      let _ = sinal.detach(sinal.observe(ev, fn(_, _) { Nil }))
      Nil
    })
  let _ = sinal.detach(keep)
  io.println("9. Attach and detach one typed subscriber of a subscribed event:")
  io.println(
    "   Latency:    "
    <> int.to_string(ns)
    <> " ns per attach and detach (10000 iterations)\n",
  )
}
