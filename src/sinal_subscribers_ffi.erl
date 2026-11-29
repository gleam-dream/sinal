-module(sinal_subscribers_ffi).

%% Sinal's subscriber table and the native bridge that dispatches to it.
%%
%% Every subscription is one row per event name in `sinal_subscribers`, a
%% public named `duplicate_bag` keyed by event name:
%%
%%     {EventName, Id, Token, Owner, Callback}
%%
%% and one reservation of its id in `sinal_reservations`, a public named
%% `set` keyed by id:
%%
%%     {Id, Token, Owner, EventNames}
%%
%% Native telemetry holds one ownerless bridge handler per exact event name,
%% `{sinal_bridge, EventName}`, whose function is `bridge/4` and whose config
%% is `nil`. The bridge reads the rows of the event that fired by the table's
%% name and runs each callback whose owner is alive. No table id is put in a
%% handler config or a closure: a named-table lookup by atom stays on ETS's
%% fast path, while a captured table id measured three times slower.
%%
%% Attach runs in the owner. It reserves the id, ensures the bridges (a
%% native call only for an event name with no bridge yet), then inserts the
%% rows. A bridge that cannot be attached leaves no row and releases the
%% reservation, so a failed attach never runs. Removal deletes the rows
%% before the reservation, so a removal interrupted half-way leaves at most
%% a reservation without rows, never a row without its reservation.

-export([
    create_tables/0,
    attach/5,
    detach/2,
    bridge/4,
    registrations/0,
    listing/0,
    owners/0,
    remove_owner/1,
    dead_owners/0,
    missing_bridges/0,
    attach_bridges/1,
    bridge_id/1
]).

-define(SUBSCRIBERS, sinal_subscribers).
-define(RESERVATIONS, sinal_reservations).

%% Creates both tables in the calling process, the holder, with the process
%% that spawned it, the application supervisor, as heir. When the tables
%% exist already, the supervisor inherited them from an earlier holder and
%% keeps them, and nothing is created.
create_tables() ->
    case ets:whereis(?SUBSCRIBERS) of
        undefined ->
            {parent, Heir} = erlang:process_info(self(), parent),
            Common = [public, named_table, {heir, Heir, sinal}],
            ?SUBSCRIBERS = ets:new(?SUBSCRIBERS, [duplicate_bag, {read_concurrency, true} | Common]),
            ?RESERVATIONS = ets:new(?RESERVATIONS, [set | Common]),
            nil;
        _ ->
            nil
    end.

%% Attaches Callback under Id for EventNames, owned by Owner, the caller.
%% Returns `{error, nil}` while a live owner holds Id. An id held by an owner
%% that has exited passes to this one. A native bridge attach that raises is
%% re-raised after the reservation is released, and no row is inserted.
attach(Id, EventNames, Owner, Token, Callback) ->
    ensure_started(),
    case reserve(Id, Token, Owner, EventNames) of
        refused ->
            {error, nil};
        reserved ->
            try
                lists:foreach(fun ensure_bridge/1, EventNames)
            catch
                Class:Reason:Stacktrace ->
                    _ = ets:delete_object(?RESERVATIONS, {Id, Token, Owner, EventNames}),
                    erlang:raise(Class, Reason, Stacktrace)
            end,
            true = ets:insert(?SUBSCRIBERS, [{Name, Id, Token, Owner, Callback} || Name <- EventNames]),
            {ok, nil}
    end.

reserve(Id, Token, Owner, EventNames) ->
    case ets:insert_new(?RESERVATIONS, {Id, Token, Owner, EventNames}) of
        true ->
            reserved;
        false ->
            case ets:lookup(?RESERVATIONS, Id) of
                [{Id, HeldToken, Holder, HeldNames}] ->
                    case erlang:is_process_alive(Holder) of
                        true ->
                            refused;
                        false ->
                            _ = remove(Id, HeldToken, HeldNames),
                            reserve(Id, Token, Owner, EventNames)
                    end;
                [] ->
                    reserve(Id, Token, Owner, EventNames)
            end
    end.

%% Starts the sinal application, which creates the tables, when it is not
%% running. The telemetry application is started by `attach_bridge` when a
%% bridge attach finds it stopped.
ensure_started() ->
    case ets:whereis(?SUBSCRIBERS) of
        undefined -> start(sinal);
        _ -> ok
    end.

start(Application) ->
    case application:ensure_all_started(Application) of
        {ok, _} -> ok;
        {error, Reason} -> erlang:error({sinal_not_started, Application, Reason})
    end.

bridge_id(EventName) ->
    {sinal_bridge, EventName}.

%% Lists the event's native handlers first, so that an event that has a
%% bridge already costs no call to the handler table server, and a stuck
%% server cannot block the attach. Only telemetry's public API is used.
ensure_bridge(EventName) ->
    case has_bridge(EventName) of
        true ->
            ok;
        false ->
            try
                attach_bridge(EventName)
            catch
                exit:{noproc, _} ->
                    start(telemetry),
                    attach_bridge(EventName)
            end
    end.

attach_bridge(EventName) ->
    case telemetry:attach(bridge_id(EventName), EventName, fun ?MODULE:bridge/4, nil) of
        ok -> ok;
        {error, already_exists} -> ok
    end.

%% `telemetry:list_handlers/1` matches by prefix and reads the handler
%% table directly, without calling its server, so a stuck server cannot
%% block it; the exact bridge id selects this event's bridge.
has_bridge(EventName) ->
    Id = bridge_id(EventName),
    lists:any(fun(#{id := HandlerId}) -> HandlerId =:= Id end,
              telemetry:list_handlers(EventName)).

%% Detaches the registration Token under Id. Returns `{error, nil}` when Id
%% holds another registration or none, or when the tables do not exist.
detach(Id, Token) ->
    try ets:lookup(?RESERVATIONS, Id) of
        [{Id, Token, _Owner, EventNames}] -> remove(Id, Token, EventNames);
        _ -> {error, nil}
    catch
        error:badarg -> {error, nil}
    end.

%% Deletes the rows of registration Token, then its reservation if it still
%% names Token. Only the caller that deletes the reservation gets `ok`.
remove(Id, Token, EventNames) ->
    lists:foreach(
        fun(Name) -> ets:select_delete(?SUBSCRIBERS, [{{Name, Id, Token, '_', '_'}, [], [true]}]) end,
        EventNames
    ),
    case ets:select_delete(?RESERVATIONS, [{{Id, Token, '_', '_'}, [], [true]}]) of
        1 -> {ok, nil};
        0 -> {error, nil}
    end.

%% The native handler of every event name that has subscribers. It never
%% raises: telemetry would detach it. It deletes nothing except the rows of
%% a callback that raised, which it then reports as
%% `[sinal, handler, failure]`.
bridge(EventName, Measurements, Metadata, _Config) ->
    Rows =
        try
            ets:lookup(?SUBSCRIBERS, EventName)
        catch
            error:badarg -> []
        end,
    run(Rows, EventName, Measurements, Metadata).

run([{_, Id, Token, Owner, Callback} | Rest], EventName, Measurements, Metadata) ->
    case erlang:is_process_alive(Owner) of
        true ->
            try
                Callback(EventName, Measurements, Metadata)
            catch
                Class:Reason:Stacktrace -> failed(EventName, Id, Token, Class, Reason, Stacktrace)
            end;
        false ->
            ok
    end,
    run(Rest, EventName, Measurements, Metadata);
run([], _, _, _) ->
    ok.

failed(EventName, Id, Token, Class, Reason, Stacktrace) ->
    try
        _ = detach(Id, Token),
        telemetry:execute(
            [sinal, handler, failure],
            #{monotonic_time => erlang:monotonic_time(), system_time => erlang:system_time()},
            #{
                event_name => EventName,
                handler_id => Id,
                kind => Class,
                reason => Reason,
                stacktrace => Stacktrace
            }
        ),
        logger:error(
            "sinal: handler ~0p of event ~0p failed and was detached: ~0p:~0p",
            [Id, EventName, Class, Reason],
            #{domain => [sinal]}
        )
    catch
        _:_ -> ok
    end.

%% Every registration as `{Id, EventNames, Owner}`.
registrations() ->
    try ets:tab2list(?RESERVATIONS) of
        Reservations -> [{Id, Names, Owner} || {Id, _, Owner, Names} <- Reservations]
    catch
        error:badarg -> []
    end.

%% Every registration as a `sinal.Handler`.
listing() ->
    [{handler, stable_id(Id), label(Id), [[atom_to_binary(A) || A <- Name] || Name <- Names], Owner}
     || {Id, Names, Owner} <- registrations()].

stable_id(Id) when is_binary(Id) -> {some, Id};
stable_id(_) -> none.

label({sinal_handler, Label, _}) -> {some, Label};
label(_) -> none.

%% Every owner named by a reservation or a row, each once.
owners() ->
    try
        lists:usort(
            ets:select(?RESERVATIONS, [{{'_', '_', '$1', '_'}, [], ['$1']}]) ++
                ets:select(?SUBSCRIBERS, [{{'_', '_', '_', '$1', '_'}, [], ['$1']}])
        )
    catch
        error:badarg -> []
    end.

dead_owners() ->
    [Owner || Owner <- owners(), not erlang:is_process_alive(Owner)].

%% Deletes every row, then every reservation, that Owner holds.
remove_owner(Owner) ->
    try
        _ = ets:select_delete(?SUBSCRIBERS, [{{'_', '_', '_', Owner, '_'}, [], [true]}]),
        _ = ets:select_delete(?RESERVATIONS, [{{'_', '_', Owner, '_'}, [], [true]}])
    catch
        error:badarg -> ok
    end,
    nil.

%% The event names that have a row but no native bridge, read from the
%% native table without calling its server.
missing_bridges() ->
    try
        Names = lists:usort(ets:select(?SUBSCRIBERS, [{{'$1', '_', '_', '_', '_'}, [], ['$1']}])),
        [Name || Name <- Names, not has_bridge(Name)]
    catch
        _:_ -> []
    end.

%% Attaches a bridge for each event name. A native call that raises, as when
%% the handler table server does not answer, skips that name until the next
%% sweep.
attach_bridges(EventNames) ->
    lists:foreach(
        fun(Name) ->
            try
                ensure_bridge(Name)
            catch
                _:_ -> ok
            end
        end,
        EventNames
    ),
    nil.
