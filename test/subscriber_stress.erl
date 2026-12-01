-module(subscriber_stress).

%% A bounded randomized stress of Sinal's subscriber table under injected
%% faults, driven through the public `sinal` API. Owners attach, detach,
%% return and are killed; racers contend for a few stable ids; emitters
%% fire throughout; the native handler table is suspended, the janitor and
%% the table holder are killed, and bridges are detached from outside.
%%
%% `run/2` returns the violations it found, empty when every check holds:
%% - every worker ends normally, and every detach of a live attachment
%%   returns `Ok(Nil)`;
%% - a callback whose attach raised never runs;
%% - once the faults stop, the owners park and the janitor has swept, every
%%   subscription of a live owner is in `sinal.handlers()` with its label,
%%   event and owner and delivers, no detached or dead owner's callback
%%   runs, every listed event has a bridge, and killing every owner leaves
%%   no subscription.
%%
%% The janitor and the holder are killed at most once every 3.5 s together,
%% inside the application supervisor's default restart tolerance.

-export([run/2]).

-define(EVENTS, 12).
-define(SHARED_IDS, 6).

run(DurationMs, Seed) ->
    rand:seed(exsss, {Seed, Seed * 7 + 1, Seed * 13 + 2}),
    {ok, _} = application:ensure_all_started(sinal),
    Ref = make_ref(),
    Tables = [ets:new(stress, [public, set, {write_concurrency, true}]) || _ <- lists:seq(1, 4)],
    [Ran, Failed, Expected, Owners] = Tables,
    ets:new(subscriber_stress_counts, [public, named_table, set, {write_concurrency, true}]),
    Gate = spawn(fun() -> gate() end),
    State = #{ran => Ran, failed => Failed, expected => Expected, owners => Owners, ref => Ref, gate => Gate},
    Stop = erlang:monotonic_time(millisecond) + DurationMs,
    Workers =
        [spawn_seeded(fun() -> emitter(Stop) end) || _ <- lists:seq(1, 4)] ++
            [spawn_seeded(fun() -> spawner(State, Stop) end)] ++
            [spawn_seeded(fun() -> killer(State, Stop) end)] ++
            [spawn_seeded(fun() -> racer(State, Stop) end) || _ <- lists:seq(1, 4)] ++
            [spawn_seeded(fun() -> bridge_detacher(Stop) end),
             spawn_seeded(fun() -> infrastructure_killer(Stop) end),
             spawn_seeded(fun() -> suspender(Stop) end)],
    Stopped = [{Worker, await(Worker)} || Worker <- Workers],
    _ = sys:resume(telemetry_handler_table),
    _ = sys:get_state(telemetry_handler_table),
    Abnormal = [Reason || {_, Reason} <- Stopped, Reason =/= normal],
    Checked = quiesce(State),
    %% Read after `quiesce`, which waits for the owners' last actions.
    Violations =
        [{worker_exited, Abnormal} || Abnormal =/= []] ++
            [{Kind, N} || {{violation, Kind}, N} <- ets:tab2list(subscriber_stress_counts)] ++
            Checked,
    exit(Gate, kill),
    io:format("subscriber_stress seed=~p ~p~n", [Seed, lists:sort(ets:tab2list(subscriber_stress_counts))]),
    [ets:delete(Table) || Table <- [subscriber_stress_counts | Tables]],
    Violations.

count(Key) ->
    ets:update_counter(subscriber_stress_counts, Key, 1, {Key, 0}).

spawn_seeded(Fun) ->
    Seed = rand:uniform(1 bsl 40),
    {Pid, _} = spawn_monitor(fun() -> rand:seed(exsss, {Seed, Seed + 1, Seed + 2}), Fun() end),
    Pid.

await(Pid) ->
    receive {'DOWN', _, process, Pid, Reason} -> Reason end.

violation(Kind) ->
    count({violation, Kind}).

%% Kills Pid and returns once it has exited.
kill_and_await(Pid) ->
    Monitor = erlang:monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Monitor, process, Pid, _} -> ok end.

%% Lets owners change their subscriptions (attach, detach, exit) only while
%% the run is open. `close` waits for every change in progress, then admits
%% no more, so every owner still alive stays as the snapshot finds it.
gate() ->
    gate(#{}, none).

gate(Active, Closing) ->
    receive
        {act, Pid} when Closing =:= none ->
            Monitor = erlang:monitor(process, Pid),
            Pid ! go,
            gate(Active#{Pid => Monitor}, Closing);
        {done, _Pid, exiting} ->
            %% An owner on its way out stays active until it is gone, so
            %% `close` never completes while its subscriptions can still run.
            gate(Active, Closing);
        {done, Pid, staying} ->
            case Active of
                #{Pid := Monitor} -> erlang:demonitor(Monitor, [flush]);
                _ -> ok
            end,
            settle(maps:remove(Pid, Active), Closing);
        {'DOWN', _, process, Pid, _} ->
            settle(maps:remove(Pid, Active), Closing);
        {close, From} ->
            settle(Active, From)
    end.

settle(Active, Closing) when Closing =/= none, map_size(Active) =:= 0 ->
    Closing ! closed,
    receive never -> ok end;
settle(Active, Closing) ->
    gate(Active, Closing).

%% Runs Action while the gate admits changes. Action returns
%% `{exiting, Result}` when the owner exits right after it, else
%% `{staying, Result}`.
act(Gate, Action) ->
    Gate ! {act, self()},
    receive go -> ok end,
    {Fate, Result} = Action(),
    Gate ! {done, self(), Fate},
    Result.

running(Stop) -> erlang:monotonic_time(millisecond) < Stop.

name(N) -> [<<"subscriber_stress">>, <<"e", (integer_to_binary(N))/binary>>].
event(N) -> sinal:event(name(N), 'sinal@fields':int(<<"n">>), 'sinal@fields':empty()).
random_event() -> event(rand:uniform(?EVENTS)).

emitter(Stop) ->
    case running(Stop) of
        true -> sinal:emit(random_event(), 1, nil), count(emits), emitter(Stop);
        false -> ok
    end.

%% A callback that records that its token ran.
callback(Ran, Token) ->
    fun(_N, _Metadata) -> ets:insert(Ran, {Token}), nil end.

attach(State, Event, Name) ->
    #{ran := Ran, failed := Failed} = State,
    Token = make_ref(),
    Subscription0 = sinal:subscription(Event, callback(Ran, Token)),
    Subscription =
        case Name of
            {label, Label} -> sinal:with_label(Subscription0, Label);
            {id, Id} -> sinal:with_id(Subscription0, Id)
        end,
    try sinal:attach(Subscription) of
        {ok, Attachment} -> count(attached), {ok, Token, Attachment};
        {error, _} -> count(refused), refused
    catch
        _:_ -> count(raised), ets:insert(Failed, {Token}), failed
    end.

spawner(State, Stop) ->
    #{owners := Owners} = State,
    case running(Stop) of
        true ->
            case ets:info(Owners, size) < 150 of
                true ->
                    Pid = spawn(fun() -> owner(State) end),
                    ets:insert(Owners, {Pid});
                false ->
                    timer:sleep(1)
            end,
            spawner(State, Stop);
        false ->
            ok
    end.

owner(State) ->
    #{expected := Expected, owners := Owners, gate := Gate} = State,
    Mine = act(Gate, fun() ->
        Attached = [{Token, Attachment, Event, Label}
                    || _ <- lists:seq(1, rand:uniform(4)),
                       Event <- [random_event()],
                       Label <- [label()],
                       {ok, Token, Attachment} <- [attach(State, Event, {label, Label})]],
        [ets:insert(Expected, {Token, self(), Event, Label}) || {Token, _, Event, Label} <- Attached],
        {staying, Attached}
    end),
    timer:sleep(rand:uniform(200)),
    Exits = act(Gate, fun() ->
        case Mine of
            [{Token, Attachment, _, _} | _] ->
                case rand:uniform(2) of
                    1 ->
                        ets:delete(Expected, Token),
                        case sinal:detach(Attachment) of
                            {ok, nil} -> ok;
                            {error, nil} -> violation(own_detach_refused)
                        end;
                    2 ->
                        ok
                end;
            [] ->
                ok
        end,
        case rand:uniform(3) of
            1 ->
                [ets:delete(Expected, T) || {T, _, _, _} <- Mine],
                ets:delete(Owners, self()),
                {exiting, true};
            _ ->
                {staying, false}
        end
    end),
    case Exits of
        true -> ok;
        false -> receive never -> ok end
    end.

label() ->
    <<"subscriber_stress_", (integer_to_binary(erlang:unique_integer([positive])))/binary>>.

killer(State, Stop) ->
    #{owners := Owners, expected := Expected} = State,
    case running(Stop) of
        true ->
            timer:sleep(2),
            case ets:tab2list(Owners) of
                [] ->
                    ok;
                List ->
                    {Pid} = lists:nth(rand:uniform(length(List)), List),
                    kill_and_await(Pid),
                    count(owners_killed),
                    ets:delete(Owners, Pid),
                    ets:match_delete(Expected, {'_', Pid, '_', '_'})
            end,
            killer(State, Stop);
        false ->
            ok
    end.

%% Attaches and detaches a few stable ids from changing processes.
racer(State, Stop) ->
    case running(Stop) of
        true ->
            Id = <<"subscriber_stress_shared_", (integer_to_binary(rand:uniform(?SHARED_IDS)))/binary>>,
            Event = event(rand:uniform(3)),
            Self = self(),
            Pid = spawn(fun() ->
                            Result = attach(State, Event, {id, Id}),
                            Self ! {attached, self(), Result},
                            receive detach -> ok end,
                            Detached =
                                case Result of
                                    {ok, _, Attachment} -> sinal:detach(Attachment);
                                    _ -> {ok, nil}
                                end,
                            Self ! {detached, self(), Detached}
                        end),
            receive {attached, Pid, _} -> ok end,
            case rand:uniform(2) of
                1 ->
                    Pid ! detach,
                    receive
                        {detached, Pid, {ok, nil}} -> ok;
                        {detached, Pid, {error, nil}} -> violation(racer_detach_refused)
                    end;
                2 ->
                    kill_and_await(Pid)
            end,
            racer(State, Stop);
        false ->
            ok
    end.

bridge_detacher(Stop) ->
    case running(Stop) of
        true ->
            timer:sleep(rand:uniform(500)),
            [_, Segment] = name(rand:uniform(?EVENTS)),
            EventName = [subscriber_stress, binary_to_atom(Segment)],
            %% Joined before the next fault, so no detach outlives the run.
            {Detacher, _} = spawn_monitor(fun() -> telemetry:detach({sinal_bridge, EventName}) end),
            await(Detacher),
            count(bridge_detaches),
            bridge_detacher(Stop);
        false ->
            ok
    end.

infrastructure_killer(Stop) ->
    timer:sleep(3500),
    case running(Stop) of
        true ->
            Target =
                case rand:uniform(2) of
                    1 -> whereis(sinal_janitor);
                    2 -> ets:info(sinal_subscribers, owner)
                end,
            {ok, Supervisor} = application:get_supervisor(sinal),
            case is_pid(Target) andalso Target =/= Supervisor of
                true -> count(infrastructure_kills), exit(Target, kill);
                false -> ok
            end,
            infrastructure_killer(Stop);
        false ->
            ok
    end.

suspender(Stop) ->
    timer:sleep(500 + rand:uniform(1000)),
    case running(Stop) of
        true ->
            ok = sys:suspend(telemetry_handler_table),
            count(handler_table_suspensions),
            timer:sleep(200 + rand:uniform(800)),
            ok = sys:resume(telemetry_handler_table),
            suspender(Stop);
        false ->
            ok
    end.

quiesce(State) ->
    #{ran := Ran, failed := Failed, expected := Expected, owners := Owners, gate := Gate} = State,
    FailedRan = [Token || {Token} <- ets:tab2list(Failed), ets:member(Ran, Token)],
    %% Owners park: none detaches or exits between the snapshot and the probe.
    Gate ! {close, self()},
    receive closed -> ok end,
    await_janitor(),
    nil = 'sinal@internal@janitor':sweep(),
    ets:delete_all_objects(Ran),
    Live = [{Token, Pid, Event, Label} || {Token, Pid, Event, Label} <- ets:tab2list(Expected),
                                          is_process_alive(Pid)],
    Listed = stress_handlers(),
    Unlisted = [Label || {_, Pid, Event, Label} <- Live,
                         not lists:member({handler, {labelled, Label}, [event_name(Event)], Pid}, Listed)],
    [sinal:emit(event(N), 1, nil) || N <- lists:seq(1, ?EVENTS)],
    Silent = [Token || {Token, _, _, _} <- Live, not ets:member(Ran, Token)],
    LiveTokens = [Token || {Token, _, _, _} <- Live],
    Stray = [Token || {Token} <- ets:tab2list(Ran), not lists:member(Token, LiveTokens)],
    Unbridged = [Name || {handler, _, Names, _} <- Listed, Name <- Names,
                         not bridged(Name)],
    Survivors = [Pid || {Pid} <- ets:tab2list(Owners)] ++ [Pid || {_, Pid, _, _} <- ets:tab2list(Expected)],
    [kill_and_await(Pid) || Pid <- lists:usort(Survivors)],
    nil = 'sinal@internal@janitor':sweep(),
    Left = stress_handlers(),
    [{failed_attach_ran, length(FailedRan)} || FailedRan =/= []] ++
        [{live_subscription_unlisted, length(Unlisted)} || Unlisted =/= []] ++
        [{live_subscription_silent, length(Silent)} || Silent =/= []] ++
        [{detached_or_dead_ran, length(Stray)} || Stray =/= []] ++
        [{event_without_bridge, lists:usort(Unbridged)} || Unbridged =/= []] ++
        [{left_after_all_owners_exited, length(Left)} || Left =/= []].

event_name(Event) ->
    [<<"subscriber_stress">>, _] = Name = sinal:name(Event),
    Name.

await_janitor() ->
    case whereis(sinal_janitor) of
        undefined -> timer:sleep(10), await_janitor();
        _ -> ok
    end.

%% Sinal's public listing of this run's subscriptions.
stress_handlers() ->
    [H || {handler, _, [[<<"subscriber_stress">>, _] | _], _} = H <- sinal:handlers()].

bridged(Name) ->
    EventName = [binary_to_atom(Segment) || Segment <- Name],
    lists:any(fun(#{id := Id}) -> Id =:= {sinal_bridge, EventName} end, telemetry:list_handlers(EventName)).
