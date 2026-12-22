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
    attach/4,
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

%% Creates each missing table in the calling process, the holder, with the
%% process that spawned it, the application supervisor, as heir. A table
%% that exists already was inherited by the supervisor from an earlier
%% holder, which may have exited between creating one table and the other.
create_tables() ->
    {parent, Heir} = erlang:process_info(self(), parent),
    Common = [public, named_table, {heir, Heir, sinal}],
    create_table(?SUBSCRIBERS, [duplicate_bag, {read_concurrency, true} | Common]),
    create_table(?RESERVATIONS, [set | Common]),
    nil.

create_table(Name, Options) ->
    case ets:whereis(Name) of
        undefined -> Name = ets:new(Name, Options);
        _ -> Name
    end.

%% Attaches under Id one callback for each event name in Callbacks, owned by
%% Owner, the caller.
%% Returns `{error, nil}` while a live owner holds Id. An id held by an owner
%% that has exited passes to this one. A native bridge attach that raises is
%% re-raised after the reservation is released, and no row is inserted.
%%
%% The reservation and the rows go into the incarnation of the tables that
%% existed when the attach started, by their table ids. When the sinal
%% application restarts during the attach, those tables are gone: the attach
%% releases what it can of its reservation and raises, instead of writing a
%% subscription into new tables that hold no reservation for it.
attach(Id, Callbacks, Owner, Token) ->
    EventNames = [Name || {Name, _} <- Callbacks],
    {Subscribers, Reservations} = ensure_started(),
    Reservation = {Id, Token, Owner, EventNames},
    try reserve(Subscribers, Reservations, Reservation) of
        refused ->
            {error, nil};
        reserved ->
            try
                lists:foreach(fun ensure_bridge/1, EventNames),
                ets:insert(Subscribers, [{Name, Id, Token, Owner, Callback} || {Name, Callback} <- Callbacks])
            of
                true -> {ok, nil}
            catch
                Class:Reason:Stacktrace ->
                    release(Reservations, Reservation),
                    reraise(Subscribers, Reservations, Class, Reason, Stacktrace)
            end
    catch
        Class:Reason:Stacktrace ->
            reraise(Subscribers, Reservations, Class, Reason, Stacktrace)
    end.

%% Raises `sinal_restarted_during_attach` when either table of this attach
%% is gone, and the original exception otherwise.
reraise(Subscribers, Reservations, Class, Reason, Stacktrace) ->
    case ets:info(Subscribers, id) =:= undefined orelse ets:info(Reservations, id) =:= undefined of
        true -> erlang:error(sinal_restarted_during_attach);
        false -> erlang:raise(Class, Reason, Stacktrace)
    end.

release(Reservations, Reservation) ->
    try
        ets:delete_object(Reservations, Reservation)
    catch
        error:badarg -> true
    end.

reserve(Subscribers, Reservations, {Id, _, _, _} = Reservation) ->
    case ets:insert_new(Reservations, Reservation) of
        true ->
            reserved;
        false ->
            case ets:lookup(Reservations, Id) of
                [{Id, HeldToken, Holder, HeldNames}] ->
                    case erlang:is_process_alive(Holder) of
                        true ->
                            refused;
                        false ->
                            _ = remove(Subscribers, Reservations, Id, HeldToken, HeldNames),
                            reserve(Subscribers, Reservations, Reservation)
                    end;
                [] ->
                    reserve(Subscribers, Reservations, Reservation)
            end
    end.

%% Starts the sinal application, which creates the tables, when either
%% table is missing, and returns the table ids of both tables. The
%% telemetry application is started by `ensure_bridge` when a bridge attach
%% finds it stopped.
ensure_started() ->
    case tables() of
        {ok, Tables} ->
            Tables;
        missing ->
            start(sinal),
            case tables() of
                {ok, Tables} -> Tables;
                missing -> erlang:error(sinal_tables_missing)
            end
    end.

tables() ->
    case {ets:whereis(?SUBSCRIBERS), ets:whereis(?RESERVATIONS)} of
        {undefined, _} -> missing;
        {_, undefined} -> missing;
        Tables -> {ok, Tables}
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
    remove(?SUBSCRIBERS, ?RESERVATIONS, Id, Token, EventNames).

remove(Subscribers, Reservations, Id, Token, EventNames) ->
    lists:foreach(
        fun(Name) -> ets:select_delete(Subscribers, [{{Name, Id, Token, '_', '_'}, [], [true]}]) end,
        EventNames
    ),
    case ets:select_delete(Reservations, [{{Id, Token, '_', '_'}, [], [true]}]) of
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
                Callback(Measurements, Metadata)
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
    [{handler, handler_name(Id), [[atom_to_binary(A) || A <- Name] || Name <- Names], Owner}
     || {Id, Names, Owner} <- registrations()].

handler_name(Id) when is_binary(Id) -> {stable_id, Id};
handler_name({sinal_handler, Label, _}) -> {labelled, Label};
handler_name(_) -> anonymous.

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
