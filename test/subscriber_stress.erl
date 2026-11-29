-module(subscriber_stress).

%% A bounded randomized stress of Sinal's subscriber table under injected
%% faults, driven through the public `sinal` API. Owners attach, detach,
%% return and are killed; racers contend for a few stable ids; emitters
%% fire throughout; the native handler table is suspended, the janitor and
%% the table holder are killed, and bridges are detached from outside.
%%
%% `run/2` returns the violations it found, empty when every check holds:
%% - a callback whose attach raised never runs;
%% - once the faults stop and the janitor has swept, every subscription of
%%   a live owner is listed and delivers, no detached or dead owner's
%%   callback runs, every event with subscribers has a bridge, and killing
%%   every owner leaves no subscription.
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
    State = #{ran => Ran, failed => Failed, expected => Expected, owners => Owners, ref => Ref},
    Stop = erlang:monotonic_time(millisecond) + DurationMs,
    Workers =
        [spawn_seeded(fun() -> emitter(Stop) end) || _ <- lists:seq(1, 4)] ++
            [spawn_seeded(fun() -> spawner(State, Stop) end)] ++
            [spawn_seeded(fun() -> killer(State, Stop) end)] ++
            [spawn_seeded(fun() -> racer(State, Stop) end) || _ <- lists:seq(1, 4)] ++
            [spawn_seeded(fun() -> bridge_detacher(Stop) end),
             spawn_seeded(fun() -> infrastructure_killer(Stop) end),
             spawn_seeded(fun() -> suspender(Stop) end)],
    [await(Worker) || Worker <- Workers],
    _ = sys:resume(telemetry_handler_table),
    _ = sys:get_state(telemetry_handler_table),
    Violations = quiesce(State),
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
    receive {'DOWN', _, process, Pid, _} -> ok end.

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

attach(State, Event, Id) ->
    #{ran := Ran, failed := Failed} = State,
    Token = make_ref(),
    Subscription0 = sinal:subscription(Event, callback(Ran, Token)),
    Subscription =
        case Id of
            none -> Subscription0;
            _ -> sinal:with_id(Subscription0, Id)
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
    #{expected := Expected, owners := Owners} = State,
    Mine = [{Token, Attachment, Event}
            || _ <- lists:seq(1, rand:uniform(4)),
               Event <- [random_event()],
               {ok, Token, Attachment} <- [attach(State, Event, none)]],
    [ets:insert(Expected, {Token, self(), Event}) || {Token, _, Event} <- Mine],
    timer:sleep(rand:uniform(200)),
    case Mine of
        [{Token, Attachment, _} | _] ->
            case rand:uniform(2) of
                1 ->
                    ets:delete(Expected, Token),
                    {ok, nil} = sinal:detach(Attachment);
                2 ->
                    ok
            end;
        [] ->
            ok
    end,
    case rand:uniform(3) of
        1 ->
            [ets:delete(Expected, T) || {T, _, _} <- Mine],
            ets:delete(Owners, self());
        _ ->
            receive never -> ok end
    end.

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
                    exit(Pid, kill),
                    count(owners_killed),
                    ets:delete(Owners, Pid),
                    ets:match_delete(Expected, {'_', Pid, '_'})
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
                            Result = attach(State, Event, Id),
                            Self ! {attached, self(), Result},
                            receive detach -> ok end,
                            case Result of
                                {ok, _, Attachment} -> sinal:detach(Attachment);
                                _ -> ok
                            end,
                            Self ! {detached, self()}
                        end),
            receive {attached, Pid, _} -> ok end,
            case rand:uniform(2) of
                1 -> Pid ! detach, receive {detached, Pid} -> ok end;
                2 -> exit(Pid, kill)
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
            spawn(fun() -> telemetry:detach({sinal_bridge, EventName}) end),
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
    #{ran := Ran, failed := Failed, expected := Expected, owners := Owners} = State,
    FailedRan = [Token || {Token} <- ets:tab2list(Failed), ets:member(Ran, Token)],
    await_janitor(),
    nil = 'sinal@internal@janitor':sweep(),
    ets:delete_all_objects(Ran),
    Live = [{Token, Event} || {Token, Pid, Event} <- ets:tab2list(Expected), is_process_alive(Pid)],
    [sinal:emit(event(N), 1, nil) || N <- lists:seq(1, ?EVENTS)],
    Silent = [Token || {Token, _} <- Live, not ets:member(Ran, Token)],
    LiveTokens = [Token || {Token, _} <- Live],
    Stray = [Token || {Token} <- ets:tab2list(Ran), not lists:member(Token, LiveTokens)],
    Unbridged = [Name || {_, Names, _} <- stress_registrations(), Name <- Names,
                         not bridged(Name)],
    [exit(Pid, kill) || {Pid} <- ets:tab2list(Owners)],
    [exit(Pid, kill) || {_, Pid, _} <- ets:tab2list(Expected)],
    nil = 'sinal@internal@janitor':sweep(),
    Left = stress_registrations(),
    [{failed_attach_ran, length(FailedRan)} || FailedRan =/= []] ++
        [{live_subscription_silent, length(Silent)} || Silent =/= []] ++
        [{detached_or_dead_ran, length(Stray)} || Stray =/= []] ++
        [{event_without_bridge, lists:usort(Unbridged)} || Unbridged =/= []] ++
        [{left_after_all_owners_exited, length(Left)} || Left =/= []].

await_janitor() ->
    case whereis(sinal_janitor) of
        undefined -> timer:sleep(10), await_janitor();
        _ -> ok
    end.

stress_registrations() ->
    [R || {_, [[subscriber_stress | _] | _], _} = R <- sinal_subscribers_ffi:registrations()].

bridged(Name) ->
    lists:any(fun(#{id := Id}) -> Id =:= {sinal_bridge, Name} end, telemetry:list_handlers(Name)).
