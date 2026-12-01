#import "../.render/designlib.typ": *

#let title = [Observation]
#let accent = "teal"

#let body = [
  #section(title: "Foundation", lead: "Typed definitions, registrations, scopes, correlations and spans share the native BEAM contract.", body: [
    #goal(title: "Emit and observe caller-owned Gleam values")[One event definition binds a native name to independent measurement and metadata codecs. Producers and observers reuse it without erasing their application records.]
    #goal(title: "Interoperate with native telemetry producers and handlers")[Erlang and Elixir code receives atom-list names and native maps. Foreign maps are decoded before typed handlers run.]
    #goal(title: "Provide explicit observation lifetimes")[Applications own long-lived attachments, scoped groups and native spans. Each lifetime states what it retains and what it releases.]
    #invariant(title: "Typed handlers receive decoded declared values", enforcement: "mechanism")[Both maps must decode through the selected event before its typed callback runs. A malformed map is never passed as a partially decoded application value.]
    #invariant(title: "Work exceptions retain their original identity", enforcement: "mechanism")[A catchable work error, exit or throw retains class, reason and stacktrace through scoped cleanup and native span execution. Cleanup reporting cannot replace a work exception.]
    #invariant(title: "Atom-producing definitions come from trusted source", enforcement: "convention")[Event names, route prefixes and field keys must be source definitions (see #term("term-source-definition")). Grammar checks reject invalid spelling but cannot prove trust or bound the number of valid names.]
    #principle(title: "Own subscriptions; keep native names, maps and inline execution")[Sinal owns its subscriptions in its own #term("term-subscriber-table"), so their lifetime is decided by structures Sinal controls. Native telemetry still selects one #term("term-bridge") per event name and runs it inline in the emitting process, and Erlang and Elixir code still sees native names and maps (#adr(20)).]
  ])

  #pending-ledger(
    pending-entry(title: "Trace parentage and propagation requirements", kind: "ruling", since: "2026-10-06", adr: [#adr(7)])[A correlation can carry a trace identifier, but neither it nor a native span context carries parent-child semantics. Causation fields and OpenTelemetry propagation remain requirements to settle when a tracing adapter is designed.],
  )

  #section(title: "Observation model", lead: "Definitions, registrations and recorded occurrences have distinct ownership.", body: [
    #subsection(title: "Concept and relationship census")[Eight model subjects describe its values and live ownership: event definition, field codec, correlation, subscription, attachment, scope, span definition and span invocation. The #ctx("forwarding") context owns the forwarder incarnation and route table. Lifecycle states describe observable control flow rather than requiring those exact runtime records.
      #diagram(altitude: "L2", viewpoint: "domain-model", title: "Definitions and live lifetimes", accent: accent, flow: "top-to-bottom",
        nodes: (
          (id: "event", label: "Event definition", kind: "value-object", tint: accent),
          (id: "fields", label: "Field codec", kind: "value-object", tint: accent),
          (id: "correlation", label: "Correlation", kind: "value-object", tint: accent),
          (id: "subscription", label: "Subscription", kind: "value-object", tint: accent),
          (id: "attachment", label: "Attachment", kind: "entity", tint: accent),
          (id: "scope", label: "Subscription scope", kind: "aggregate", tint: accent),
          (id: "span", label: "Span definition", kind: "value-object", tint: accent),
          (id: "invocation", label: "Span invocation", kind: "entity", tint: accent),
        ), edges: (
          (from: "event", to: "fields", relation: "dependency", label: "1 : 2 codecs"),
          (from: "fields", to: "correlation", relation: "dependency", label: "0..n : 0..1 field values"),
          (from: "subscription", to: "event", relation: "dependency", label: "n : n selected definitions"),
          (from: "attachment", to: "subscription", relation: "dependency", label: "0..n : 1 installed description"),
          (from: "scope", to: "attachment", relation: "dependency", label: "1 : 0..n acquired registrations"),
          (from: "span", to: "event", relation: "dependency", label: "1 : 3 event roles"),
          (from: "invocation", to: "span", relation: "dependency", label: "0..n : 1 definition"),
        ), caption: [Edges describe typed definitions and ownership, rather than delivery order. A descriptor sharing a raw name with another descriptor does not establish global schema agreement.],
      )
    ]
    #subsection(title: "Immutable definitions and values")[
      #entity(title: "Event definition", description: [A reusable name and two codecs.], kind: "value-object", owner: "Definitions", lifecycle: "immutable", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Name", type: "Nonempty trusted event name", provenance: "authored")[Source-defined segments satisfying the name grammar.]
        #attribute(name: "Measurement shape", type: "Measurement field codec", provenance: "authored")[The caller measurement value and its native keys.]
        #attribute(name: "Metadata shape", type: "Metadata field codec", provenance: "authored")[The caller metadata value and its native keys.]
        #relates(cardinality: "1 : n")[May be selected by many subscriptions.]
      ]
      #entity(title: "Field codec", description: [One declared native-map shape and caller value type.], kind: "value-object", owner: "Definitions", lifecycle: "immutable", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Declared keys", type: "Ordered distinct trusted keys", provenance: "derived")[Derived at definition from the field-composition plan.]
        #attribute(name: "Encoding and decoding", type: "Caller-value transformations", provenance: "authored")[Getters and decoders preserve the declared meaning of each field.]
        #relates(cardinality: "n : n")[Composes reusable field groups into event and span roles.]
      ]
      #entity(title: "Correlation", description: [One bounded observation identifier chosen by an application.], kind: "value-object", owner: "Correlation", lifecycle: "immutable", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Value", type: "UTF-8 text of one to 128 bytes", provenance: "authored")[Provided verbatim, derived from a key, or randomly generated before constructing the value.]
        #relates(cardinality: "1 : n")[May join many work-scoped observations.]
      ]
      #entity(title: "Subscription", description: [A typed callback bound to one or more same-shaped event definitions.], kind: "value-object", owner: "Registration", lifecycle: "immutable", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Selected events", type: "Nonempty distinct event-name set", provenance: "authored")[Every selected definition has the same measurement and metadata type parameters.]
        #attribute(name: "Callbacks", type: "Handler and typed failure observer", provenance: "authored")[Closures can capture independent caller-owned configuration.]
        #attribute(name: "Identity preference", type: "Fresh identity or nonempty stable identity", provenance: "authored")[A readable label may decorate fresh identity; stable identity overrides the label.]
        #relates(cardinality: "1 : n")[May be installed repeatedly as distinct fresh attachments.]
      ]
      #entity(title: "Span definition", description: [The three typed event roles surrounding instrumented work.], kind: "value-object", owner: "Spans", lifecycle: "immutable", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Name prefix", type: "Nonempty trusted event name", provenance: "authored")[The start, stop and exception role suffixes extend this prefix.]
        #attribute(name: "Caller shapes", type: "Start metadata, extra stop measurements and stop metadata", provenance: "authored")[Independent types prevent an implicit transfer of start fields into stop metadata.]
        #relates(cardinality: "1 : n")[Defines arbitrarily many independent invocations.]
      ]
    ]
    #subsection(title: "Registration lifetime")[The subscriber table owns this lifecycle. An attachment's handle does not mutate when Sinal removes its registration; its status is observed by `handlers` and detach.
      #state-type(id: "attachment-status", title: "Registration status", variants: ("vacant", "attached", "detached", "failed"))
      #entity(id: "attachment", title: "Attachment", description: [A handle to one registration in the subscriber table.], kind: "entity", owner: "Subscriber table", lifecycle: "stateful", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Identifier", type: "Node-local handler identifier", provenance: "derived")[Derived at successful installation, or taken from the caller's stable identity.]
        #attribute(id: "status", name: "Status", type: "Registration status", provenance: "observed", state-type: "attachment-status", state-machine: "attachment-lifecycle")[The current registry relationship; it is not cached authority inside the handle.]
        #relates(cardinality: "n : 1")[Installs one subscription description.]
      ]
      #state-machine(id: "attachment-lifecycle", subject: "attachment", state-field: "status", state-type: "attachment-status", title: "Registration transitions", accent: accent, states: ("vacant", "attached", "detached", "failed"), initial: "vacant", accepting: ("detached", "failed"), transitions: (("vacant", "attached", "successful attach"), ("attached", "attached", "malformed occurrence skipped"), ("attached", "detached", "detach, owner exit or sinal application stop"), ("attached", "failed", "handler failure removes registration")), caption: [A duplicate stable identifier refuses a new acquisition and leaves the existing registration unchanged. Reusing an identifier creates a new registration with a new token; a stale handle cannot detach that replacement.])
    ]
    #subsection(title: "Scope lifetime")[A scope owns only attachments whose acquisitions completed successfully. A typed refusal skips work; a catchable exception leaves through cleanup and re-raise.
      #state-type(id: "scope-status", title: "Scope status", variants: ("acquiring", "working", "cleaning", "completed", "refused", "raised"))
      #entity(id: "scope", title: "Subscription scope", description: [One ordered acquisition and cleanup operation.], kind: "aggregate", owner: "Scope orchestration", lifecycle: "stateful", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Plan", type: "Ordered subscription plan", provenance: "authored")[Includes the exceptional cleanup reporter.]
        #attribute(name: "Acquired registrations", type: "Indexed successful attachments", provenance: "derived")[Derived at acquisition and stored newest first for reverse cleanup.]
        #attribute(id: "status", name: "Status", type: "Scope status", provenance: "derived", state-type: "scope-status", state-machine: "scope-lifecycle")[Derived from the current acquisition, work or cleanup step.]
        #relates(cardinality: "1 : 0..n")[Owns acquired attachments until cleanup is attempted.]
      ]
      #state-machine(id: "scope-lifecycle", subject: "scope", state-field: "status", state-type: "scope-status", title: "Scoped acquisition and cleanup", accent: accent, flow: "top-to-bottom", states: ("acquiring", "working", "cleaning", "completed", "refused", "raised"), initial: "acquiring", accepting: ("completed", "refused", "raised"), transitions: (("acquiring", "acquiring", "one registration succeeds"), ("acquiring", "working", "all acquired"), ("acquiring", "cleaning", "refusal or acquisition exception"), ("working", "cleaning", "return or catchable exception"), ("cleaning", "completed", "return retained with cleanup failures"), ("cleaning", "refused", "typed acquisition refusal"), ("cleaning", "raised", "original exception re-raised")), caption: [Cleanup outcome does not replace the work outcome. An exit signal that terminates the scope's process, node loss or VM loss can interrupt any nonterminal state without following a cleanup transition. The #term("term-janitor") then removes the acquired registrations.])
    ]
    #subsection(title: "Span invocation lifetime")[One native context identifies each invocation. The terminal choice is the work's normal return or catchable exception, independent of observation callback success.
      #state-type(id: "span-status", title: "Span invocation status", variants: ("not-started", "running", "stopped", "exception"))
      #entity(id: "span-invocation", title: "Span invocation", description: [One native execution of a span definition.], kind: "entity", owner: "Native span runtime", lifecycle: "stateful", domain: "Typed telemetry", tint: accent)[
        #attribute(name: "Context", type: "Native span context", provenance: "derived")[Created at invocation and shared by its start and terminal occurrences.]
        #attribute(id: "status", name: "Status", type: "Span invocation status", provenance: "derived", state-type: "span-status", state-machine: "span-lifecycle")[Derived from native execution flow.]
        #attribute(name: "Timing", type: "System time, monotonic time and native duration", provenance: "observed")[Observed from the BEAM runtime; duration is a difference of monotonic readings.]
        #relates(cardinality: "n : 1")[Runs one span definition.]
      ]
      #state-machine(id: "span-lifecycle", subject: "span-invocation", state-field: "status", state-type: "span-status", title: "Normal return and exception choose different terminals", accent: accent, states: ("not-started", "running", "stopped", "exception"), initial: "not-started", accepting: ("stopped", "exception"), transitions: (("not-started", "running", "start occurrence emitted"), ("running", "stopped", "work returns a completion"), ("running", "exception", "catchable error, exit or throw")), caption: [A returned application Error is normal completion. Uncatchable process termination can prevent any terminal occurrence.])
    ]
    #subsection(title: "Public sums and record boundaries")[These sums classify observable failure; diagnostic strings are descriptions rather than machine-readable decisions. Public returned records are read by label, so callers must not infer a frozen positional representation.
      #md-table(2, (
        [Public type], [Meaning and cases],
        [FieldError], [NotAMap; MissingField(key); InvalidField(key, decoder errors). First failure follows declaration order.],
        [AttachError], [AlreadyExists(id). Unexpected native availability, startup or call exceptions are not folded into this sum.],
        [HandlerFailure(e)], [MalformedMeasurements; MalformedMetadata; HandlerReturned(e). Error values remain caller-owned.],
        [Handler and HandlerName], [A listed registration: its name, which is a stable identifier, a label or neither, its events and its owner. Read by label.],
        [CleanupFailure], [AlreadyDetached; DetachCrashed(description). Scope cleanup retains the failing zero-based plan index.],
        [SubscriptionScopeError], [SubscriptionAttachFailed(index, attach error, rollback failures). Work never ran.],
        [SubscriptionCompletion(a)], [The normal work value and reverse-cleanup failure list. A value of Result.Error is still a normal work value.],
        [CorrelationError], [EmptyCorrelation; CorrelationTooLong(actual bytes, maximum bytes).],
        [Span Completion], [The work result, extra stop measurements and independent stop metadata.],
        [Span event records], [Start/stop/exception measurements and metadata retain separate role types; native time wrappers and context stay opaque.],
        [ExceptionKind and TimeUnit], [Error/Exit/Throw classify native exceptions; Native/Nanosecond/Microsecond/Millisecond/Second select conversion units.],
      ))
      #points(
        [There is no stored business aggregate, journaled command, persisted lifecycle or transactional event stream. Observations are transient occurrences; the subscriber table and the native bridges are node-local runtime state.],
      )
    ]
  ])
  #section(title: "Definitions and codecs", lead: "Caller types cross the native-map boundary without compulsory serialization.", body: [
    #answers(title: "Definition and codec contracts", accent: accent,
      responsibility: [Bind trusted event identity and field meaning to caller-owned values.],
      interface: [`event`, name/codecs accessors, primitive `Fields`, `include`, `success`, `optional`, `enum`, `field`, `encode`, `decode`, `check` and `keys`.],
      interactions: [Native dispatch, spans and direct forwarding share the same codecs; foreign callbacks always decode.],
      invariants: [Names are nonempty; grammar-valid declared keys are unique in one map; separate measurement and metadata maps can reuse a key.],
      failure: [Source-definition defects panic at construction; malformed maps return FieldError; caller codec exceptions remain BEAM exceptions.],
    )
    #subsection(title: "Name admission and atom ownership")[
      #points(
        [Each event-name segment and field key matches `[a-z][a-z0-9_]{0,62}` before atom creation at definition. Event and span names are nonempty; an empty route prefix is permitted because it intentionally selects every event.],
        [Validation is per segment, with a maximum of 63 ASCII bytes. There is no name-segment-count limit, key-count limit, descriptor-count limit or node atom-count quota.],
        [A valid dynamically generated tenant name can still create unbounded permanent atoms. Applications must keep variability in metadata values rather than event names, field keys or route prefixes; #adr(2) records the source-definition boundary.],
      )
      #behavior(title: "Invalid source definitions fail before use", area: "Definitions and codecs", level: "boundary")[
        #given[a definition has an invalid or empty required name, duplicate declared key, invalid optional shape, ambiguous enum name, reserved span key or duplicate selected event]
        #when[the caller constructs the definition]
        #then[construction raises a programmer-error diagnostic naming the offending definition]
        #then[the definition cannot be used to install a handler or emit an occurrence]
      ]
    ]
    #subsection(title: "Native field representation")[
      #md-table(3, (
        [Codec], [Encoded value], [Decode contract],
        [`string`], [UTF-8 binary], [Accept the Gleam string decoder's binary representation.],
        [`int`], [Integer], [Accept an integer.],
        [`float`], [Float], [Accept a float or an integer converted to float.],
        [`bool`], [Boolean atom], [Accept a boolean.],
        [`enum`], [The caller naming function's UTF-8 binary], [Accept that binary or an existing atom whose text matches a declared value name.],
        [`field`], [Any caller-encoded BEAM term], [Run the caller's dynamic decoder at one declared key.],
        [`optional`], [None omits its only key; Some writes the inner value], [Absent key, nil or undefined means None; every other term uses the inner decoder.],
        [`empty` or `success`], [Empty map], [Require a map and return the fixed success value while ignoring unrelated keys.],
      ))
      #points(
        [Native map keys are atoms, not binary aliases. Extra foreign keys are ignored, while a missing required key and an invalid present value remain distinct errors.],
        [`optional` requires exactly one declared key. Its inner encoding must not use native `nil` or `undefined` as meaningful present values because those markers denote absence.],
        [`fields.encode` runs the declared getters and encoders against an empty native map. Its type has no operational error return; this does not protect the caller from a crashing custom getter, encoder or decoder.],
      )
      #behavior(title: "Foreign values are checked at every typed boundary", area: "Definitions and codecs", level: "boundary")[
        #when[a caller decodes a foreign occurrence's declared map shape]
        #then[unrelated keys do not alter the declared value]
        #then[a non-map, absent required field or invalid present field returns a distinct classified failure]
      ]
    ]
    #subsection(title: "Record composition and effect timing")[
      #points(
        [`include(field, then:, get:)` combines the field's keys with the remaining record's keys in declaration order. The getter extracts the encoded value, while the bound decoded value enters the labelled record constructor in `success`.],
        [A nested record codec flattens its declared keys into the same native map. A duplicate across any flattened group panics at definition, while declaration order determines the first reported decode or enum-check failure.],
        [The encoding plan is built once by running the continuation with placeholder values. `field` obtains its placeholder by running the custom decoder against `nil` while discarding decode errors; therefore the decoder and builder can execute at definition before any observation exists.],
        [Decoding reruns the continuation with actual decoded values. The process-local decoding marker prevents eager reconstruction of encoding plans during that pass and is restored after either return or exception; nested decoding preserves the surrounding marker.],
        [Field selection must not depend on a prior bound value. Such selection could give the definition-time encoder and occurrence-time decoder different shapes; the public builder is intended to contain `include` calls and one `success` constructor with pure getters and decoders.],
      )
      #code-block("gleam", "pub type Delivery { Delivery(route: String, status: Int) }\n\npub fn delivery_fields() -> fields.Fields(Delivery) {\n  use status <- fields.include(fields.int(\"status\"), get: fn(m) { m.status })\n  use route <- fields.include(fields.string(\"route\"), get: fn(m) { m.route })\n  fields.success(Delivery(route:, status:))\n}")
      #points(
        [Here constructor labels preserve the route/status relationship despite the opposite declaration order. Named binding prevents a silent swap of two same-typed fields; #adr(6) records the choice.],
      )
    ]
    #subsection(title: "Enum completeness and non-silent incompatibility")[
      #points(
        [`enum` requires a nonempty value list with unique encoded names. An exhaustive naming function does not prove that the list includes every constructor of the caller's type.],
        [Encoding an unlisted value still writes its name for native observers. `fields.check` returns InvalidField for that value, while the public emit paths report the same incompatibility as a coalesced diagnostic in the producer process and still emit the occurrence.],
        [A typed observer's enum decoder rejects the unlisted name and skips that invocation. This is a definition-completeness risk rather than a delivery receipt or a handler-returned application error.],
      )
      #behavior(title: "An unlisted enum value remains diagnosable", area: "Definitions and codecs", level: "boundary")[
        #given[a caller value is absent from its enum's declared value list]
        #when[the caller emits that value]
        #then[the encoded name remains available to native observers]
        #then[the first such occurrence for the event name logs an incompatibility warning naming the event and field]
        #then[every occurrence is counted, and `diagnostics` reads the exact total]
        #then[a typed observer reports malformed input and remains installed if its failure observer returns normally]
      ]
      #points(
        [Applications test every named constructor with `fields.check` and encode/decode roundtrips. Event measurement and metadata accessors expose codecs so these checks and exact native-map assertions require no registration; this obligation is not enforced by the compiler.],
      )
    ]
    #notes(title: "Implementation and behavioral evidence")[#lnk("../../../src/sinal/fields.gleam")[Fields], #lnk("../../../src/sinal/internal/name.gleam")[name admission], #lnk("../../../src/sinal/internal/emit.gleam")[emit diagnostics], #lnk("../../../test/sinal_test.gleam")[codec tests] and #lnk("../../../test/decode_failure_test.gleam")[enum completeness tests] own the current executable boundary.]
  ])
  #section(title: "Native dispatch and registration", lead: "Native telemetry selects one bridge per event; the bridge selects Sinal's subscribers and decodes their typed definition.", body: [
    #answers(title: "Native dispatch contracts", accent: accent,
      responsibility: [Translate typed values to native maps and bind selected definitions to installed callbacks.],
      interface: [`emit`, `observe`, `observe_labelled`, `subscription`, `handler`, `with_label`, `with_id`, `attach`, `detach`, `handlers`, `diagnostics` and failure descriptions.],
      interactions: [Native telemetry runs the exported bridge function for each event name that has a bridge, with no configuration; the bridge reads that event's rows from the subscriber table by its name. Attach and detach run in the caller against Sinal's tables. Routes optionally change the dispatch process.],
      invariants: [Selected event names are distinct inside one handler; one identifier names one registration at a time; a subscription runs only while its owner is alive; measurement decoding precedes metadata decoding and handler invocation.],
      failure: [Malformed input skips one invocation; returned handler error or callback exception removes the whole registration; only a new event name's bridge attach can raise beyond AttachError, and it leaves no registration.],
    )
    #subsection(title: "Emission authority and inline execution")[
      #points(
        [`sinal.emit` encodes measurements and metadata before looking up the longest matching route. With no route, native execute runs the event's bridge, and the bridge runs its subscribers, in the current producer process before returning Nil; #adr(1) records why dispatch stays inline and native, and #adr(20) why the bridge sits between.],
        [A slow or blocked handler delays the producer without a Sinal deadline. Different producer processes may concurrently invoke the same handler, and neither the bridge nor native telemetry supplies an order between handlers selected for one occurrence.],
        [The callback sees the native execution process as its `self()`. Process-dictionary state is whatever exists in that process; forwarding does not copy producer-local context, so work identity must travel as an explicit metadata field.],
        [Handler failure isolation covers catchable callback error, exit and throw. Arbitrary linked-process exits, untrappable kill, custom encoder exceptions or VM termination can still terminate the current process; a callback's failure isolation is not a guarantee against every action a handler can perform.],
      )
      #behavior(title: "Unrouted dispatch completes in the producer", area: "Native dispatch and registration", level: "boundary")[
        #given[the occurrence's name matches no route]
        #when[a producer emits the occurrence]
        #then[selected handlers execute in the producer's process before emission returns]
        #then[a catchable handler failure does not become the producer's application error]
      ]
      #points(
        [A descriptor constrains cooperating Gleam callers, not the node's raw name. Independent descriptors can share the same name with different codecs, and every typed callback therefore decodes rather than trusting the producer's type.],
      )
    ]
    #subsection(title: "Pure subscriptions and installed identity")[
      #points(
        [`observe` is the common infallible one-event path with a fresh identifier and coalesced diagnostic reporting for decode failures. `observe_labelled` adds a readable label without requiring label uniqueness or a typed attach result.],
        [`subscription` describes the same infallible callback without installing it. `handler` describes one fallible callback and failure observer for a nonempty list of same-shaped events; it returns the selected descriptor to both callbacks and refuses repeated names as definition bugs.],
        [Different measurement or metadata shapes belong in separate subscriptions. Their callbacks remain typed before the opaque Subscription values are grouped into a heterogeneous plan.],
        [Fresh identity is `{sinal_handler, N}` or `{sinal_handler, Label, N}`, where N comes from a node-local positive unique integer. Labels accept arbitrary strings, create no atoms, and are diagnostic names rather than collision keys.],
        [`with_id` replaces the complete identity with the supplied nonempty string. A duplicate held by a live owner returns AlreadyExists(id), and labels do not decorate that stable identity. Identities are Sinal's, not native handler identifiers: raw native code cannot detach a subscription, and `handlers` lists each registration's stable identity or label, events and owner.],
      )
      #behavior(title: "A duplicate stable identifier preserves the incumbent", area: "Native dispatch and registration", level: "boundary")[
        #given[the subscription's chosen identifier is already in use]
        #when[the caller attaches the subscription]
        #then[attachment is refused with the conflicting identifier]
        #then[the existing registration is unchanged]
      ]
      #points(
        [Subscription construction installs nothing, but opaque closures may retain caller resources. Applications bound the count and lifetime of subscriptions and captured values; no library subscription-count or capture-size limit exists.],
      )
    ]
    #subsection(title: "Coalesced diagnostics")[
      #points(
        [Sinal reports two conditions of its own without failing the emitter: an emitted value absent from its enum list, and an ordinary subscription's invocation skipped by a decode failure. Either can repeat on every occurrence of an event, so a report per occurrence would make the producer's cost depend on the logger and let whoever triggers the condition choose the log volume.],
        [Each condition is counted per event name for the life of the node. The first occurrence logs one warning in the process that met the condition; every later occurrence only increments the counter and builds no message.],
        [`diagnostics` reads every counter on demand and returns each condition with its exact total. Reading does not reset a counter, so any reporter can poll it and derive a rate from two readings; Sinal runs no timer and pushes no report. #adr(19) records why counts are pulled rather than emitted.],
        [A `handler`'s own failure observer is unchanged: the caller owns that policy.],
        [Counters live in node-wide storage keyed by condition and event name. Both come from source, so the key set is bounded.],
      )
      #behavior(title: "A repeated diagnostic logs once and is counted", area: "Native dispatch and registration", level: "boundary")[
        #given[a diagnostic condition already occurred for an event name]
        #when[the condition occurs again for that name]
        #then[no further warning is logged]
        #then[the occurrence is counted, and `diagnostics` reports the exact total whenever it is read]
      ]
    ]
    #subsection(title: "Decode failure, handler error and callback exception")[
      #md-table(3, (
        [Outcome], [Typed observer], [Registration consequence],
        [Measurements fail to decode], [MalformedMeasurements; metadata decode and run are skipped], [Registration stays if failure observer returns.],
        [Metadata fails to decode], [MalformedMetadata; run is skipped], [Registration stays if failure observer returns.],
        [Run returns Ok], [No failure notification], [Registration remains.],
        [Run returns Error(e)], [HandlerReturned(e), then adapter raises], [Entire registration removed; Sinal failure occurrence emitted.],
        [Run or failure observer raises], [Unexpected exception does not enter the caller's e], [Entire registration removed; Sinal failure occurrence emitted.],
      ))
      #points(
        [The ordinary subscription reports a decode failure as a coalesced diagnostic and retains the registration. A custom failure observer that raises converts even a malformed-data path into callback failure; #adr(4) records the retained-handler rule.],
        [A multi-event registration fails as one identity. Failure during one selected event removes it from every selected event, while an unrelated registration continues to receive occurrences.],
        [The bridge catches the failure, removes the registration and emits `[sinal, handler, failure]` through native telemetry, with the measurements and metadata of telemetry's own failure occurrence except the handler configuration: the triggering name, handler identifier, exception class, reason and stacktrace. It also logs one error. The bridge itself never raises, so native telemetry never detaches it and the event's other subscribers keep receiving.],
        [Opaque Subscription and Attachment types do not make captured data secret from native code. The subscriber table is public, so any process can read the typed closures in it; applications must avoid capturing credentials or other sensitive data they cannot expose to native code, and Sinal does not redact them.],
      )
      #behavior(title: "Malformed data skips one callback invocation", area: "Native dispatch and registration", level: "boundary")[
        #given[one selected occurrence has malformed measurements or metadata]
        #given[the failure observer returns normally]
        #when[the registration receives the occurrence]
        #then[the typed work callback does not run for that occurrence]
        #then[the failure observer receives the classified decode failure and selected event]
        #then[later compatible occurrences can still reach the registration]
      ]
      #behavior(title: "A failed handler removes its whole registration", area: "Native dispatch and registration", level: "boundary")[
        #given[a selected typed handler returns an error or its callback raises]
        #when[the bridge handles that failure]
        #then[the registration is removed from every selected event]
        #then[observers of `[sinal, handler, failure]` receive the identifier and exception evidence]
        #then[the event's other registrations keep receiving occurrences]
      ]
    ]
    #subsection(title: "Subscriber table and bridges")[
      #points(
        [A #term("term-subscription") is installed as one row per selected event in the #term("term-subscriber-table"), keyed by event name, and one reservation of its identifier in a separate table keyed by identifier. Each row names the registration's identifier, token, owner and typed callback. Both are public named ETS tables that a #term("term-holder") owns, with Sinal's application supervisor as heir, so a holder exit loses no subscription.],
        [Native telemetry holds one #term("term-bridge") per exact event name that has ever had a subscriber, under the identifier `{sinal_bridge, EventName}`, with an exported function and no configuration. The bridge reads the event's rows by the table's name, skips every row whose owner is not alive, runs each callback and catches what it raises. No table identifier is put in a native configuration or closure: a captured table identifier measured about three times slower under concurrent emitters than a lookup by name.],
        [Attach runs in the caller. It reserves the identifier, makes sure every selected event has its bridge, then inserts the rows. Sinal uses only telemetry's public API: it finds an existing bridge with `telemetry:list_handlers`, which reads the native table without a call to telemetry's handler table server, so only the first attach to an event name makes a native call, and that call starts the telemetry application when it finds it stopped. Stopping telemetry loses every native handler on the node: Sinal's sweep restores its own bridges, but handlers other code attached natively stay lost until that code attaches them again. When that call raises, as when the server does not answer within its 5,000 ms call timeout, the attach releases the reservation and re-raises: no row was inserted, so the failed attach never runs, and a retry under the same identifier attaches. A bridge that lands after such a failure has no row to run.],
        [Detach also runs in the caller. It deletes the registration's rows, then its reservation only while the reservation still names the handle's token, so a stale handle returns Error(Nil) and cannot detach a registration that reuses the identifier, and of two concurrent detaches of one attachment only one returns Ok. Removal deletes rows before the reservation, so an interrupted removal can leave a reservation without rows but never a row without its reservation.],
        [Detach removes future selection but does not wait for an already selected callback. A second detach reports absence rather than idempotent success.],
        [Attach starts the `sinal` and `telemetry` applications through ensure_all_started when either is absent; a start failure raises a BEAM error, not AlreadyExists. Emit starts neither: without a bridge it reaches no subscriber. Stopping `telemetry` removes the bridges but not the subscriptions, which deliver again once the janitor's sweep or the next attach to their event attaches the bridge again. Stopping `sinal` deletes the tables, and the remaining bridges then reach nothing. An attach writes its rows into the table incarnation in which it reserved its identifier, so an attach during which `sinal` restarted raises instead of leaving a subscription that nothing lists or detaches.],
        [Bridges are never detached by Sinal, so native telemetry keeps one per event name that ever had a subscriber; event names come from source, so their number is bounded. Native `telemetry.persist/0` preserves bridges across its storage migration.],
      )
      #behavior(title: "An attach to a bridged event needs no native call", area: "Native dispatch and registration", level: "boundary")[
        #given[the event already has its bridge]
        #given[native telemetry does not answer attach requests]
        #when[a process attaches a subscription of that event]
        #then[the attach returns at once and the subscription receives the next occurrence]
      ]
      #behavior(title: "A failed bridge attach leaves nothing", area: "Native dispatch and registration", level: "boundary")[
        #given[the event has no bridge and native telemetry does not answer attach requests]
        #when[a process attaches the first subscription of that event]
        #then[the attach raises once the native call times out]
        #then[the subscription is not listed and never runs, even after the bridge lands]
        #then[an attach under the same identifier succeeds]
      ]
      #behavior(title: "Detach leaves selected callbacks able to finish", area: "Native dispatch and registration", level: "boundary")[
        #given[another process already selected the callback]
        #when[the caller detaches its registration]
        #then[later lookup cannot select that registration]
        #then[the selected callback may finish after detach returns]
      ]
    ]
    #notes(title: "Implementation and behavioral evidence")[#lnk("../../../src/sinal.gleam")[Public dispatch and registration], #lnk("../../../src/sinal_subscribers_ffi.erl")[subscriber table and bridge], #lnk("../../../test/sinal_test.gleam")[native interoperability and failure tests], #lnk("../../../test/subscriber_table_test.gleam")[fault-injection tests] and #lnk("../../../test/sinal_telemetry_start_test.gleam")[fresh-VM startup test] describe this boundary.]
  ])
  #section(title: "Subscription scopes", lead: "A scope retains work outcomes while making registration cleanup visible.", body: [
    #answers(title: "Scope ownership contracts", accent: accent,
      responsibility: [Acquire an ordered plan, run work only after complete acquisition, and attempt reverse cleanup.],
      interface: [`subscriptions`, `with_exception_cleanup_reporter`, `with_subscriptions`, indexed failure records and completion/error descriptions.],
      interactions: [Attach and detach supply effects; the Erlang scope shim captures all catchable exception classes and preserves re-raise evidence.],
      invariants: [Every known successful acquisition receives a cleanup attempt on ordinary or catchable exit; cleanup never replaces the normal work value or original exception.],
      failure: [Typed acquisition refusal returns an indexed error plus rollback failures; acquisition/work exception re-raises after cleaning known registrations; an exit signal that terminates the scope's process skips the scope's cleanup, and the janitor removes the registrations instead.],
    )
    #subsection(title: "Acquisition, rollback and completion")[
      #points(
        [A SubscriptionPlan may be empty and combines subscriptions with unrelated caller measurement, metadata and error types. Its exceptional cleanup reporter defaults to a silent callback.],
        [Acquisition follows list order with zero-based indexes. Each successful attach adds a cleanup closure to the front of the acquired list, fixing reverse cleanup order without a later sort.],
        [A typed refusal detaches all preceding successful acquisitions and returns SubscriptionAttachFailed with the failing index, AlreadyExists and rollback failures. Work does not run, and no later plan entry is attempted.],
        [If acquisition raises, the same rollback runs for known successful acquisitions before the original exception is re-raised. The failing attach itself leaves no registration and its identifier free.],
        [After ordinary work return, every acquired cleanup is attempted. SubscriptionCompletion retains the work result beside failures listed in reverse acquisition order; a returned business Error does not trigger exceptional cleanup.],
        [AlreadyDetached means the registration was absent when cleanup ran, including removal after handler failure. That absence meets the removal objective but remains a visible cleanup failure rather than certifying that the handler stayed attached during work.],
      )
      #behavior(title: "A refused acquisition skips the scoped work", area: "Subscription scopes", level: "boundary")[
        #given[an earlier subset of the plan attached successfully]
        #when[a later subscription's attach is refused]
        #then[work is not invoked]
        #then[earlier successful registrations receive cleanup attempts in reverse order]
        #then[the result identifies the refused index and every failed rollback attempt]
      ]
      #behavior(title: "Normal completion retains independent cleanup failures", area: "Subscription scopes", level: "boundary")[
        #when[scoped work returns normally]
        #then[the returned work value is preserved]
        #then[all known registrations receive reverse-order cleanup attempts]
        #then[each failed cleanup remains indexed beside the work value]
      ]
    ]
    #subsection(title: "Exceptional cleanup and resource limits")[
      #points(
        [The scope shim catches error, exit and throw with their stacktrace. Each detach runs independently so one detach exception does not skip later cleanup attempts.],
        [A work or acquisition exception's cleanup failures reach the configured reporter because there is no completion result to return. A reporter exception is caught and discarded before re-raising the original work exception; #adr(5) records this outcome separation.],
        [Installation and removal are sequential rather than atomic. Concurrent emitters can see a partial registration set, and callbacks selected in another process can finish after scope exit.],
        [Captured resources must outlive independently executing callbacks, or applications must exclude concurrent emission during the scope. Scoped registration is suitable for explicit diagnostic/test lifetimes; it does not imply safe dynamic per-request subscriptions over a node-global event name.],
        [There is no work deadline, cleanup deadline or cancellation token in the scope API. The scope's own cleanup runs in the calling process, so any exit signal that terminates that process (a linked process exiting, a supervisor shutdown, a kill) bypasses it, and the registrations stop running at once and the janitor removes them after the exit; a new event name's bridge attach and user callback behavior still determine blocking.],
      )
      #behavior(title: "Cleanup reporting cannot replace a work exception", area: "Subscription scopes", level: "boundary")[
        #given[scoped work raises a catchable exception]
        #when[the scope attempts cleanup]
        #then[every known registration receives a cleanup attempt]
        #then[cleanup failures are offered to the configured reporter]
        #then[the original exception class, reason and stacktrace are re-raised even if the reporter raises]
      ]
    ]
    #subsection(title: "Registration ownership")[
      #points(
        [Cleanup that runs in the registering process cannot outlive that process. Every registration therefore has an #term("term-owner"), the process that attached it, and it never outlives that owner: the bridge runs a row only while its owner is alive, and a #term("term-janitor") in Sinal's own OTP application monitors each owner and deletes the owner's rows and reservations when the owner exits, whatever the exit reason. #adr(16) records why every registration has an owner, and #adr(20) why the record of ownership is Sinal's own table.],
        [Owner cleanup touches only Sinal's tables, so it completes while telemetry's handler table server is stuck. After inserting its rows, attach asks the janitor to monitor the owner; it does not wait for an answer, and a janitor that is slow or restarting delays only the removal of rows that no longer run.],
        [The tables are the one record of ownership; the janitor keeps only one monitor per owner. A restarted janitor reads the owners back from the tables and monitors them again, so the owners that exited while no janitor ran are handled at once. A periodic sweep deletes the rows and reservations of owners that are not alive, monitors any owner it does not, and attaches again any missing bridge from a separate process, so a bridge that foreign code detached delivers again and a stuck handler table server never blocks the janitor. Handlers attached by other libraries through native telemetry are not in Sinal's tables and are left alone.],
        [A stable identifier still held by an owner that is not alive passes to the next owner that attaches it: the attach removes the old registration by its token and reserves the identifier, so a supervisor restart of a process that attaches under a stable identifier does not depend on the order of the old owner's exit and the new attach. An owner's exit removes only the registrations that name it.],
        [A callback that another process selected before its owner exited can still finish.],
      )
      #behavior(title: "An owner's exit removes its registrations", area: "Subscription scopes", level: "boundary")[
        #given[a process attached a registration]
        #when[the process exits for any reason, including an exit signal it could not catch]
        #then[later occurrences do not reach its handler, even before the janitor removes it]
        #then[the janitor removes the registration, even while native telemetry does not answer]
      ]
      #behavior(title: "A janitor or holder restart loses no registration", area: "Subscription scopes", level: "boundary")[
        #given[the janitor or the holder exits while owners hold registrations]
        #when[an owner exits before the janitor is restarted]
        #then[the restarted janitor removes that owner's registrations]
        #then[the registrations of live owners keep delivering]
      ]
      #behavior(title: "Detach ends the owner binding", area: "Subscription scopes", level: "boundary")[
        #given[a registration was detached by its attachment]
        #when[its owner exits later]
        #then[a registration that reuses the identifier stays attached]
      ]
    ]
    #notes(title: "Implementation and behavioral evidence")[#lnk("../../../src/sinal/internal/janitor.gleam")[Janitor process], #lnk("../../../src/sinal/internal/holder.gleam")[table holder], #lnk("../../../test/owner_test.gleam")[owner exit tests], #lnk("../../../test/subscriber_table_test.gleam")[fault-injection and randomized stress tests], #lnk("../../../src/sinal.gleam")[Subscription acquisition], #lnk("../../../src/sinal_scope_ffi.erl")[exception and cleanup shim], #lnk("../../../test/api_control_test.gleam")[heterogeneous scope tests] and #lnk("../../../test/sinal_test.gleam")[scope and in-flight detach tests] own the observable cases.]
  ])
  #section(title: "Bounded collection", lead: "A collector retains the newest entries and nothing else.", body: [
    #answers(title: "Collection contracts", accent: accent,
      responsibility: [Attach a fixed list of sources and retain the newest application-typed entries for an in-process reader.],
      interface: [`attach_all`; `collector.new`, `with_capacity`, `source`, `source_with`, `supervised`, `record`, `entries` and `recorded`.],
      interactions: [Sources are ordinary subscriptions under stable identifiers. Their handlers write to storage owned by the collector's supervised process, from the process that runs the handler.],
      invariants: [The store never holds more entries than its capacity; a writer never waits for the collector's process or for a reader.],
      failure: [Without a running collector an entry is discarded; a restart starts empty; an invalid capacity or an occupied storage name fails the start.],
    )
    #subsection(title: "Why the package holds a collector")[
      #points(
        [Applications that follow work across packages each wrote the same module: one handler per package event, an entry type, and a process that keeps every entry in a list. That list grows for the life of the process. The #term("term-collector") gives those applications and their tests one bounded store; #adr(17) records why it belongs here although export and aggregation do not.],
        [The collector retains #term("term-collector-entry") values for a reader in the same node. It serializes nothing, aggregates nothing, retries nothing and keeps nothing across a restart, so the export no-goal in the root foundation is unchanged.],
      )
    ]
    #subsection(title: "Bounds, placement and lifetime")[
      #points(
        [Capacity counts entries, 1,024 by default. A new entry overwrites the oldest; the count of entries handed to the running incarnation stays readable, so a reader can tell how many were overwritten. Entry size is the application's choice and is not bounded.],
        [A source's handler builds the entry and writes it in the process that runs the handler: the producer, or the forwarder for a routed occurrence. There is no mailbox between handler and store, so nothing queues and an unrouted occurrence is readable as soon as its emit returns.],
        [Entries are ordered by one shared sequence. Writers separated by a full capacity of entries can leave an older entry in a newer one's place, so ordering is best effort under concurrency and capacity should far exceed the number of concurrent producers.],
        [The store belongs to one incarnation of the collector's process and disappears with it. The process attaches its sources with `attach_all` while it starts, so it is their #term("term-owner") and its exit detaches them. Each source is attached under an identifier derived from the collector's name and the source's position, so a replacement takes the identifiers over from the incarnation it replaces and one occurrence is never recorded by two incarnations. An identifier held by another live process fails the start and leaves no source attached.],
        [A source function that raises is a failed handler: Sinal removes it, and the next restart attaches it again. A malformed occurrence is skipped as for any ordinary subscription.],
        [`attach_all` installs a group of subscriptions in order, owned by the calling process, and returns their attachments. A refusal or an exception detaches the subscriptions already installed and reports as a scope acquisition does, so a group is never left partly attached by a typed refusal.],
      )
      #behavior(title: "A full collector overwrites its oldest entry", area: "Bounded collection", level: "boundary")[
        #given[a running collector already holds its capacity of entries]
        #when[a source records another entry]
        #then[the oldest entry is no longer retained]
        #then[the retained entries, oldest first, end with the new entry]
      ]
      #behavior(title: "A restarted collector starts empty with one handler per source", area: "Bounded collection", level: "boundary")[
        #given[the collector's process was restarted by its supervisor]
        #when[a source's event occurs once]
        #then[exactly one entry is retained]
      ]
      #behavior(title: "A refused group attach leaves no member attached", area: "Bounded collection", level: "boundary")[
        #given[one subscription of a group names an identifier already in use]
        #when[the caller attaches the group]
        #then[the result names the refused index]
        #then[the group's earlier subscriptions are detached and later ones are not attempted]
      ]
    ]
    #notes(title: "Implementation and behavioral evidence")[#lnk("../../../src/sinal/collector.gleam")[Collector], #lnk("../../../src/sinal_collector_ffi.erl")[bounded store], #lnk("../../../test/collector_test.gleam")[collector tests] and #lnk("../../../test/api_control_test.gleam")[group attach tests] own the observable cases.]
  ])
  #section(title: "Correlation", lead: "A small shared value joins package-owned observations without owning their lifecycle.", body: [
    #answers(title: "Correlation contracts", accent: accent,
      responsibility: [Admit a bounded observation value and expose interoperable optional or required metadata fields.],
      interface: [`from_string`, `from_key`, `unique`, `to_string`, `field`, `required_field`, `max_bytes` and `describe_error`.],
      interactions: [Applications select the unit of work; emitting packages propagate the value explicitly across helper processes and called packages.],
      invariants: [The opaque value contains one to 128 UTF-8 bytes; optional and required field forms share one key and one present representation.],
      failure: [Verbatim empty or oversized input is refused; foreign invalid values fail decoding; randomness or crypto runtime failures can raise.],
    )
    #subsection(title: "Selection, validation and stable derivation")[
      #points(
        [`from_string` accepts one to 128 bytes verbatim and distinguishes empty from oversized input. The limit counts bytes rather than characters and therefore applies equally to multibyte external identifiers.],
        [`from_key` keeps a key that fits and hashes an empty or oversized key to 64 lowercase hexadecimal SHA-256 characters. The same key produces the same correlation across nodes and runs; every empty key therefore shares the same value.],
        [Stable hashing is suitable when application keys are used only for joining observations. A header or remote identifier that must remain verifiable verbatim uses `from_string`; hashing is not validation, authentication, secrecy or an injective identity protocol.],
        [`unique` draws 128 cryptographically random bits and emits 32 lowercase hexadecimal characters, redrawing an all-zero value. This has the shape of a W3C trace identifier and supplies probabilistic uniqueness rather than a coordinated global registry.],
        [Correlation is independent of package invocation ids and native SpanContext. Multiple calls of one business operation can share a correlation while keeping their own call/run/request identifiers; #adr(7) records the selected scope.],
      )
      #behavior(title: "Stable key derivation preserves joins", area: "Correlation", level: "boundary")[
        #when[the caller derives a correlation from an application key]
        #then[a key within the admitted byte range is preserved verbatim]
        #then[an empty or oversized key produces its deterministic digest]
        #then[repeated derivation of the same key produces the same value]
      ]
    ]
    #subsection(title: "Shared metadata contract and propagation")[
      #points(
        [The native key is the atom `correlation`; a present value is its UTF-8 binary. `field()` wraps required_field in a one-key optional codec, so None omits the key and foreign absent/nil/undefined values decode as None.],
        [`required_field()` decodes only a present binary within the admitted byte range. Optional and required readers interoperate for present values; a required reader rejects an absent value rather than inventing a correlation.],
        [A library generally accepts Option(Correlation) where work starts and copies it into every work-scoped occurrence and dependency call. Packages with an always-selected work value may use the required field; a Sinal observer must match the producer's possibility of absence.],
        [Start and stop span metadata are independent, so callers supply the correlation in both when terminal-only observers need it. Process-dictionary lookup and PID joins are not propagation contracts.],
        [Correlation has unbounded cardinality. Applications must not use it as a metric tag, and no Sinal limit bounds the number of distinct admitted values or records retained by an external collector.],
      )
      #behavior(title: "Required correlation readers reject absent values", area: "Correlation", level: "boundary")[
        #given[a selected occurrence supplies no correlation]
        #when[a required correlation observer decodes the metadata]
        #then[the typed callback is skipped with a missing-field failure]
        #then[the registration remains when its failure observer returns normally]
      ]
    ]
    #notes(title: "Implementation and public consumer evidence")[#lnk("../../../src/sinal/correlation.gleam")[Correlation] and #lnk("../../../test/correlation_test.gleam")[byte bounds and field interoperability] define the package boundary. The support_desk consumer carries a required ticket correlation across Fabric, Saga, HTTP Gun and LLM Wire; SSO Portal uses optional package values and labelled handlers rather than inferring identity from execution processes.]
  ])
  #section(title: "Native spans", lead: "The producer owns timing; routes own where the span's handlers run.", body: [
    #answers(title: "Span contracts", accent: accent,
      responsibility: [Define and run typed start, stop and exception observations around one synchronous work call.],
      interface: [`define`, `events`, `run`, Completion, role records, explicit time-unit readers and exception-term accessors.],
      interactions: [Sinal reproduces the span protocol of native telemetry span/3 (clocks, context, terminal choice and exception re-raise) in the producer and dispatches each occurrence as `sinal.emit` does; the same Fields codecs describe caller data.],
      invariants: [Protocol-owned keys cannot be overwritten; start and terminal share a context; ordinary work values produce stop rather than exception.],
      failure: [Reserved-key definitions panic; malformed foreign timing fails decoding; catchable work/encoding exception emits exception and re-raises, while uncatchable termination can omit a terminal.],
    )
    #subsection(title: "Event roles and owned fields")[
      #md-table(3, (
        [Role], [Measurements], [Metadata],
        [Start], [System time and monotonic time], [Caller start metadata plus telemetry_span_context.],
        [Stop], [Duration, monotonic time and caller extra measurements], [Caller stop metadata plus the same telemetry_span_context.],
        [Exception], [Duration and monotonic time], [Caller start metadata plus context, kind, native reason and stacktrace.],
      ))
      #points(
        [`events(span)` derives typed descriptors by appending start, stop and exception suffixes to one trusted name prefix. Each role can be observed independently, and native terms survive without JSON conversion.],
        [Extra stop measurements cannot declare duration or monotonic_time. Start metadata cannot declare telemetry_span_context, kind, reason or stacktrace, while stop metadata cannot declare telemetry_span_context.],
        [Start and stop caller metadata are independent. Stop does not inherit fields merely because they appeared at start; exception carries the start metadata with native exception details.],
        [Native context is opaque and supports equality. Context is shared within an invocation and distinct across invocations, while nested span contexts imply no parent-child trace relationship.],
        [SystemTime, MonotonicTime and NativeDuration wrap checked integer fields in separate types. Readers require an explicit TimeUnit; native conversion follows BEAM integer conversion semantics, and a foreign integer is not additionally constrained to a nonnegative duration by the decoder.],
        [ExceptionReason and ExceptionStacktrace retain arbitrary BEAM values behind opaque wrappers. Their explicit dynamic accessors are the escape boundary for applications that need native inspection.],
      )
    ]
    #subsection(title: "Execution, terminal selection and failure timing")[
      #points(
        [`run` encodes start metadata before entering native span execution. A custom encoder exception at that point prevents start and work execution.],
        [Span execution records the initial monotonic value, dispatches start, invokes work and uses its Completion result to encode extra stop measurements and stop metadata. Timing measures the native span interval and can include inline instrumentation delay; it is not promised to measure only the body.],
        [A normally returned Completion emits stop and returns its result unchanged. That result may itself be Result.Error, which is a business value rather than a raised exception.],
        [A catchable work exception, or a catchable exception while encoding its completion, follows native exception emission using start metadata, then re-raises its original triple. Completion encoders are caller code; the total encoder signature does not make them non-raising.],
        [Each span occurrence follows routes exactly as `sinal.emit` does: under a route its handlers run in the forwarder, and a full or unavailable forwarder drops it as any routed occurrence, so a handler can see start without stop. The clocks, the work and the re-raise stay in the producer. #adr(18) records the ruling. Spans have no deadline or cancellation setting; unrouted span handlers run inline and can delay span execution, and an untrappable termination can prevent terminal delivery.],
      )
      #behavior(title: "Normal business errors end a span with stop", area: "Native spans", level: "boundary")[
        #given[work returns a completion whose business result is an error value]
        #when[the span completes normally]
        #then[stop is emitted with the caller's independent stop metadata]
        #then[the error value is returned unchanged]
        #then[no exception occurrence is emitted for that returned value]
      ]
      #behavior(title: "A catchable work exception retains native evidence", area: "Native spans", level: "boundary")[
        #when[instrumented work raises a catchable error, exit or throw]
        #then[the exception occurrence shares the start context and carries its class, reason and stacktrace]
        #then[the original exception is re-raised]
        #then[stop is not emitted for that invocation]
      ]
      #points(
        [Nested normal execution observes outer start, inner start, inner terminal and outer terminal. Handler order within any one occurrence remains unspecified, and separate processes need no global span order.],
      )
    ]
    #notes(title: "Implementation and behavioral evidence")[#lnk("../../../src/sinal/span.gleam")[Typed native spans], #lnk("../../../src/sinal_ffi.erl")[native span adapter], #lnk("../../../test/sinal_test.gleam")[terminal, context and native-term tests] and #lnk("../../../test/api_control_test.gleam")[explicit unit and malformed timing tests] retain the native semantics.]
  ])
]
