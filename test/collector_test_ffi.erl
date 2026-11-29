-module(collector_test_ffi).

-export([trace_receives/1, await_restart/2, handler_count/1, terminate_child/1]).

%% Makes the calling process the tracer of every message Pid receives.
trace_receives(Pid) ->
    1 = erlang:trace(Pid, true, ['receive']),
    nil.

%% Blocks until Supervisor, traced by the caller, has received the exit of
%% Child and has handled it. The supervisor restarts the child while it
%% handles that exit, and the call made here queues behind the exit.
await_restart(Supervisor, Child) ->
    receive
        {trace, Supervisor, 'receive', {'EXIT', Child, _}} ->
            _ = supervisor:which_children(Supervisor),
            {ok, nil}
    after 5000 ->
        {error, nil}
    end.

%% How many sinal subscriptions observe exactly this event name.
handler_count(Name) ->
    EventName = [binary_to_atom(Segment) || Segment <- Name],
    length([R || {_, Names, _} = R <- sinal_subscribers_ffi:registrations(), lists:member(EventName, Names)]).

%% Stops the supervisor's only child, the collector.
terminate_child(Supervisor) ->
    [{Id, _, _, _}] = supervisor:which_children(Supervisor),
    ok = supervisor:terminate_child(Supervisor, Id),
    nil.
