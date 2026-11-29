<a id="adr-0020"></a>

# 0020: Detach a raised install by its token

Date: 2026-11-29
Status: Accepted

## Context

The janitor installs each handler with a native `telemetry:attach_many` call, which is a synchronous call to telemetry's `telemetry_handler_table` server with the default 5,000 ms timeout. The call can time out and raise while its insert is still queued at that server, which applies it later. The janitor re-raised the exception to the caller without monitoring the owner or detaching the token. A late-applied handler then had no attachment, its owner's exit removed it only if the janitor watched that owner for another reason, and a retry under the same `with_id` identifier was refused while the handler stayed.

Telemetry 1.4.2 sends inserts and deletes as `gen_server:call` requests to the one locally registered `telemetry_handler_table` process. Erlang delivers messages from one process to another in the order they were sent, and the server handles its requests in mailbox order, so a request the janitor sends after a timed-out insert is handled after that insert. That holds only for a request of the server's own protocol. A `sys` message, such as the `sys:get_state` that the janitor first used, is answered even by a suspended server while the insert stays queued.

## Decision

When the native install raises, the janitor detaches the registration by its token before it re-raises the exception, and it monitors the owner. The detach first makes a delete call for a fresh reference to the handler table server, which removes nothing and is handled after the queued insert. Only when the server answers it does the janitor look up the token and delete the identifier while its configuration carries the token, so the detach removes that registration and no other. When the server does not answer within the call timeout, as while it is suspended, the janitor skips the lookup, because the insert may still land and the lookup would miss it. Watching the owner is the backstop for that case: the handler may then stay until its owner exits, and a retry under the same identifier is refused until then.

## Consequences

- A raised attach leaves no handler, and a retry with the same identifier attaches, whenever the handler table server answers the janitor's request. When it does not answer, the raised attach gives no such guarantee.
- A cancellation or reconciliation protocol for a queued native insert is unnecessary.
- An install that raises costs up to two more round trips to the handler table server, each bounded by the call timeout, and its owner is monitored until it exits.
- The ordering holds only while the same handler table process receives both requests. If that server exits in between, the queued insert is lost with it and the detach finds nothing.
- The detach can itself raise. The janitor ignores its failure and still watches the owner, so the owner's exit removes a handler that remains.
