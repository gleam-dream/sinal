-module(subscriber_table_test_ffi).

-export([
    suspend_handler_table/0,
    resume_handler_table/0,
    bridge_attached/1,
    detach_bridge/1,
    table_owner/0,
    await_holder_restart/1,
    native_attach/3,
    native_detach/1,
    capture/1,
    gather/2,
    failure_record/2,
    attach_native_noops/2,
    detach_native_noops/2,
    emit_native/1,
    noop/4,
    concurrent_emits/2,
    private_telemetry_references/0,
    restart_sinal/0
]).

%% Suspends telemetry's handler table server: every native attach and
%% detach waits on it until `resume_handler_table`.
suspend_handler_table() ->
    ok = sys:suspend(telemetry_handler_table),
    nil.

%% Resumes it and returns once it has applied every request queued while it
%% was suspended.
resume_handler_table() ->
    ok = sys:resume(telemetry_handler_table),
    _ = sys:get_state(telemetry_handler_table),
    nil.

names(Name) ->
    [binary_to_atom(Segment, utf8) || Segment <- Name].

%% True when Sinal's native bridge for exactly this event is attached.
bridge_attached(Name) ->
    EventName = names(Name),
    lists:any(fun(#{id := Id}) -> Id =:= {sinal_bridge, EventName} end,
              telemetry:list_handlers(EventName)).

%% Detaches Sinal's bridge for this event the way foreign native code could.
detach_bridge(Name) ->
    _ = telemetry:detach({sinal_bridge, names(Name)}),
    nil.

%% The process that owns Sinal's subscriber table.
table_owner() ->
    ets:info(sinal_subscribers, owner).

%% Kills the holder Pid and returns once sinal's application supervisor has
%% handled its exit and restarted it: `which_children` is answered after.
await_holder_restart(Pid) ->
    Monitor = erlang:monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Monitor, process, Pid, _} -> ok end,
    {ok, Supervisor} = application:get_supervisor(sinal),
    _ = supervisor:which_children(Supervisor),
    nil.

%% A native handler of the given events, as another library attaches one.
native_attach(Id, EventNames, Callback) ->
    case telemetry:attach_many(Id, EventNames, fun native_handle/4, Callback) of
        ok -> {ok, nil};
        {error, already_exists} -> {error, nil}
    end.

native_handle(EventName, Measurements, Metadata, Callback) ->
    Callback(EventName, Measurements, Metadata).

native_detach(Id) ->
    case telemetry:detach(Id) of
        ok -> {ok, nil};
        {error, not_found} -> {error, nil}
    end.

capture(Work) ->
    try Work() of
        Value -> {returned, Value}
    catch
        Class:Reason -> {raised, {Class, Reason}}
    end.

%% Starts Count processes that each wait for a go signal, then run Work, and
%% returns every result once all are done. The start signal goes out only
%% after every process is waiting, so the runs overlap.
gather(Count, Work) ->
    Self = self(),
    Pids = [spawn(fun() ->
                      Self ! {ready, self()},
                      receive go -> ok end,
                      Self ! {done, self(), Work()},
                      receive stop -> ok end
                  end)
            || _ <- lists:seq(1, Count)],
    [receive {ready, Pid} -> ok end || Pid <- Pids],
    [Pid ! go || Pid <- Pids],
    Results = [receive {done, Pid, Result} -> Result end || Pid <- Pids],
    {Results, Pids}.

%% The event name, handler id and exception class of a
%% `[sinal, handler, failure]` occurrence.
failure_record(Measurements, Metadata) ->
    #{monotonic_time := Monotonic, system_time := System} = Measurements,
    true = is_integer(Monotonic) andalso is_integer(System),
    #{event_name := EventName, handler_id := Id, kind := Kind, stacktrace := Stacktrace} = Metadata,
    true = is_list(Stacktrace),
    {[atom_to_binary(A) || A <- EventName], Id, atom_to_binary(Kind)}.

%% Benchmark helpers: Count raw native no-op handlers of one event, emitted
%% with `telemetry:execute`, and a timed run of one emitter per scheduler.
attach_native_noops(Name, Count) ->
    EventName = names(Name),
    [ok = telemetry:attach({bench_noop, EventName, I}, EventName, fun ?MODULE:noop/4, nil)
     || I <- lists:seq(1, Count)],
    nil.

detach_native_noops(Name, Count) ->
    EventName = names(Name),
    [telemetry:detach({bench_noop, EventName, I}) || I <- lists:seq(1, Count)],
    nil.

noop(_, _, _, _) -> ok.

emit_native(EventName) ->
    telemetry:execute(EventName, #{value => 1}, #{}),
    nil.

concurrent_emits(Emit, DurationMs) ->
    Count = erlang:system_info(schedulers_online),
    Self = self(),
    Deadline = erlang:monotonic_time(millisecond) + DurationMs,
    Pids = [spawn(fun() -> Self ! {emitted, emit_until(Emit, Deadline, 0)} end)
            || _ <- lists:seq(1, Count)],
    {Count, lists:sum([receive {emitted, N} -> N end || _ <- Pids])}.

emit_until(Emit, Deadline, N) ->
    case N rem 64 =:= 0 andalso erlang:monotonic_time(millisecond) >= Deadline of
        true -> N;
        false -> Emit(), emit_until(Emit, Deadline, N + 1)
    end.

%% Every reference in Sinal's source to a telemetry module other than the
%% public `telemetry` module, as `<<"file: module">>`: remote calls and
%% `fun M:F/A` in src/*.erl, and the module of each `@external(erlang, ...)`
%% in src/**/*.gleam.
private_telemetry_references() ->
    Erlang = [{F, "\\b(telemetry_[a-z0-9_]+):[a-z']"} || F <- filelib:wildcard("src/*.erl")],
    Gleam = [{F, "@external\\(\\s*erlang\\s*,\\s*\"(telemetry_[a-z0-9_]*)\""} || F <- filelib:wildcard("src/**/*.gleam")],
    lists:usort([iolist_to_binary([F, ": ", M])
                 || {F, Pattern} <- Erlang ++ Gleam,
                    {ok, Source} <- [file:read_file(F)],
                    {match, Matches} <- [re:run(Source, Pattern, [global, {capture, all_but_first, binary}])],
                    [M] <- Matches]).

%% Stops the sinal application, which deletes its tables, and starts it
%% again with new ones.
restart_sinal() ->
    ok = application:stop(sinal),
    {ok, _} = application:ensure_all_started(sinal),
    nil.
