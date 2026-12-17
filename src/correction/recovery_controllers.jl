# Included inside CorrectionRecovery. Both scopes use a single release. Coupled
# scopes additionally track readiness and adoption for each selected controller.
selected_controllers(scope::Tuple, ::Nothing) = scope
selected_controllers(scope::Tuple, selection) = throw(
    ArgumentError("resume requires a nonempty bounded collection of controller names")
)
function selected_controllers(
    scope::Tuple,
    selection::Union{Tuple{Vararg{AbstractString}},AbstractVector{<:AbstractString}},
)
    1 <= length(selection) <= length(scope) || throw(
        ArgumentError("resume requires a nonempty bounded collection of controller names"),
    )
    names = Tuple(String.(selection))
    allunique(names) && all(in(scope), names) ||
        throw(ArgumentError("resume selection must contain distinct scoped controllers"))
    return names
end

function fresh_close_evidence(
    operation, snapshot, selected, after_sequence; require_reference = true
)
    require_reference && !fresh_reference(operation, snapshot, after_sequence) && return false
    # Scalar recovery uses the reference alone. Even a one-member coupled
    # scope must provide separate evidence from each selected controller.
    proofs = controller_readiness(snapshot)
    isnothing(proofs) && return true
    now = Clocks.time_nanos(operation.coordinator.clock)
    timeout = min(operation.reference_timeout_ns, snapshot.reference_timeout_ns)
    return all(eachindex(selected)) do index
        proof = proofs[index]
        !selected[index] || (
            proof.guarded && proof.ready && proof.sequence > after_sequence &&
            fresh_within(now, proof.timestamp_ns, timeout)
        )
    end
end

function require_released(operation, snapshot, virtual_generation)
    require_scope(operation, snapshot)
    snapshot.recovery_state === :released &&
    !snapshot.inhibited &&
    snapshot.release_token == operation.coordinator.recovery_generation &&
    snapshot.requested_generation == snapshot.active_generation == virtual_generation ||
        throw(ControlClient.UnknownOutcome("recovery release changed during close adoption"))
    return nothing
end

release_for_close!(
    operation::Operation,
    close::CloseLoop,
    before::RecoverySnapshot,
    pending;
    deadline::Int64,
    check,
) = (close, before.requested_generation)

function release_for_close!(
    operation::Operation,
    release::ReleaseRecovery,
    before::RecoverySnapshot,
    pending;
    deadline::Int64,
    check,
)
    coordinator = operation.coordinator
    reply = write_property!(
        operation,
        RECOVERY_PREFIX * "release-token",
        RecoveryRunner.RunnerScalar(:long, Int64(release.generation));
        deadline,
        check,
    )
    virtual_generation = generation_for(reply, RECOVERY_NODE)
    virtual_generation > before.requested_generation ||
        throw(ArgumentError("release transaction did not advance"))
    snapshot = snapshot!(operation; deadline, check)
    while state(coordinator) === :Releasing
        sample_cycle!(operation)
        require_controller_values(operation, snapshot)
        require_scope(operation, snapshot)
        snapshot.requested_generation == virtual_generation &&
        snapshot.active_generation <= virtual_generation ||
            throw(ControlClient.UnknownOutcome("release transaction generation changed"))
        if snapshot.recovery_state === :released &&
            snapshot.active_generation == virtual_generation
            require_released(operation, snapshot, virtual_generation)
            if fresh_close_evidence(operation, snapshot, pending, before.source_sequence)
                close = observe_release!(
                    coordinator,
                    ReleaseObservation(
                        snapshot.owner_instance,
                        coordinator.token,
                        snapshot.serial,
                        snapshot.recovery_generation,
                        !snapshot.inhibited,
                        closed(snapshot),
                        true,
                        true,
                        true,
                    ),
                )
                close === nothing &&
                    throw(ControlClient.UnknownOutcome("release prerequisites changed"))
                return close, virtual_generation
            end
        end
        pause_control!(operation; deadline, check)
        snapshot = snapshot!(operation; deadline, check)
    end
    throw(ControlClient.UnknownOutcome("close is not authorized"))
end

# The wire precondition always covers the entire scope, even when only one
# of several controllers is being closed. Keep the Hsm's scalar/tuple distinction.
close_scope(::SingleController, operation, pending) =
    ((operation.controller,), (operation.coordinator.loop_generation,), (pending,))
close_scope(::CoupledControllers, operation, pending) =
    (operation.controller, operation.coordinator.loop_generation, pending)

staged_generations(::SingleController, generations) = only(generations)
staged_generations(::CoupledControllers, generations) = generations

function stage_close!(scope, operation, effect::CloseLoop, pending, release; deadline, check)
    coordinator = operation.coordinator
    names, generations, selected = close_scope(scope, operation, pending)
    controllers = map((name, generation) -> name => Int64(generation), names, generations)
    expected = RecoveryRunner.RecoveryClose(
        effect.owner_instance, operation.request_token, Int64(coordinator.recovery_generation),
        Int64(release), controllers,
    )
    changes = Dict(
        names[index] * ":closed" => RecoveryRunner.RunnerScalar(:bool, true) for
        index in eachindex(selected) if selected[index]
    )
    command = RecoveryRunner.RunnerCommand(:properties_set, operation.graph, changes, expected)
    reply = write_properties!(operation, command; deadline, check)
    staged = map(selected, names, generations) do closing, name, active
        closing ? generation_for(reply, name) : active
    end
    staged!(coordinator, effect, staged_generations(scope, staged))
end

function close_selection(::SingleController, operation, controllers)
    selected_controllers((operation.controller,), controllers)
    coordinator = operation.coordinator
    coordinator.failure === nothing && state(coordinator) === :Holding ||
        throw(ArgumentError("resume requires this operation's verified Holding state"))
    return (; pending = true, target = true)
end

function close_selection(::CoupledControllers, operation, controllers)
    coordinator = operation.coordinator
    coordinator.failure === nothing && state(coordinator) in (:Holding, :PartiallyClosed) ||
        throw(
            ArgumentError("resume requires verified Holding or a partially reclosed scope")
        )
    names = selected_controllers(operation.controller, controllers)
    selected = map(name -> name in names, operation.controller)
    pending = map(
        (selected, closed) -> selected && !closed, selected, coordinator.target_closed
    )
    any(pending) || throw(ArgumentError("selected controllers are already closed"))
    target = map(|, coordinator.target_closed, selected)
    return (; pending, target)
end

"""
    resume!(operation; deadline, check=ControlClient.NO_CHECK, controllers=nothing)

Explicitly resume this held operation, with fresh readiness and reference evidence.

Release and close are each sent once. A refused, uncertain or expired release
never sends CloseLoop and the coordinator remains latched for reconciliation.
For a plural scope, `controllers=("name", ...)` selects the controllers to close;
the default selects all. Remaining guarded controllers may be explicitly resumed
later on the same partially closed operation, using their own fresh evidence.
That later call does not repeat recovery or release. A controller already closed
by this operation is never reopened by selecting another controller.
"""
function resume!(
    operation::Operation;
    deadline::Int64,
    check = ControlClient.NO_CHECK,
    controllers = nothing,
)
    coordinator = operation.coordinator
    scope = controller_scope(operation)
    (; pending, target) = close_selection(scope, operation, controllers)
    first_close = state(coordinator) === :Holding
    try
        running!(operation.channel; deadline, check)
        before = snapshot!(operation; deadline, check)
        started = operation.channel.last_at_ns::Int64
        while true
            sample_cycle!(operation)
            require_scope(operation, before)
            require_controller_values(operation, before, coordinator.target_closed)
            if first_close
                before.recovery_state === :applied && before.inhibited ||
                    throw(ControlClient.UnknownOutcome("held recovery inhibition changed"))
            else
                require_released(operation, before, before.requested_generation)
            end
            fresh_close_evidence(
                operation, before, pending, operation.reference_sequence;
                require_reference = first_close,
            ) && break
            fresh_within(
                Clocks.time_nanos(coordinator.clock), started, coordinator.timeout_ns
            ) || throw(
                ControlClient.UnknownOutcome(
                    "fresh selected-controller proof did not arrive"
                ),
            )
            pause_control!(operation; deadline, check)
            before = snapshot!(operation; deadline, check)
        end
        observe_reference!(
            coordinator,
            ReferenceObservation(
                before.owner_instance,
                coordinator.token,
                before.serial,
                before.recovery_generation,
                true,
                true,
                true,
            ),
        )
        effect = request_close!(
            coordinator,
            before.owner_instance,
            coordinator.token;
            closed = target,
            released = !first_close,
        )
        effect, virtual_generation = release_for_close!(
            operation, effect, before, pending; deadline, check
        )
        stage_close!(scope, operation, effect, pending, virtual_generation; deadline, check)
        snapshot = snapshot!(operation; deadline, check)
        while state(coordinator) === :Closing
            sample_cycle!(operation)
            require_released(operation, snapshot, virtual_generation)
            observe_loop!(coordinator, snapshot)
            state(coordinator) === :Closed && return operation
            if state(coordinator) === :PartiallyClosed
                # A later subset must supply evidence newer than this adoption.
                operation.reference_sequence = snapshot.source_sequence
                return operation
            end
            pause_control!(operation; deadline, check)
            snapshot = snapshot!(operation; deadline, check)
        end
        throw(ControlClient.UnknownOutcome("close adoption is unverified"))
    catch error
        throw(recovery_error(operation, error))
    end
end
