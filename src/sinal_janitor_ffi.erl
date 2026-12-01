-module(sinal_janitor_ffi).

-export([name/0, send/2]).

%% The janitor's registered name. One fixed atom, written in source.
name() ->
    sinal_janitor.

%% Sends Message to janitor process Pid as a message to its name, so the
%% request reaches that incarnation and no later one.
send(Pid, Message) ->
    Pid ! {name(), Message},
    nil.
