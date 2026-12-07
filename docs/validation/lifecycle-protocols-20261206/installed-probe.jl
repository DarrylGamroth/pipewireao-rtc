# Exercise the owner that handles installed admission on the revision under test.
# Each caller supplies S (MediaSession) and constructs a fresh proof per startup.
@static if isdefined(S, :InstalledProof)
    new_proof() = S.InstalledProof()
    proof_receipt!(m, ::Nothing, ticket, result) = S.complete!(m, ticket, result)
    function proof_receipt!(m, proof, ticket, result)
        event = S.EffectCompleted(ticket, result, S.Clocks.time_nanos(m.clock))
        S.installed_complete!(m, proof, event)
        return nothing
    end
    proof_status!(m, proof, request) = S.submit_status!(m, proof, request)
    proof_publication!(m, proof) = S.proof_published!(m, proof)
else
    new_proof() = nothing
    proof_receipt!(m, proof, ticket, result) = S.complete!(m, ticket, result)
    proof_status!(m, proof, request) = S.submit!(m, request)
    proof_publication!(m, proof) = S.Hsm.dispatch!(m, :ReadyPublished)
end
