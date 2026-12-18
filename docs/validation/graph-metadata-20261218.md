# Session graph publication, 18 December 2026

The RTC worktree at `~/.codex/worktrees/graph-metadata/pipewireao-rtc` started
clean on `codex/graph-metadata` from `22c2c62f8388b2cbf1e0dcc564f7ec918ac44227`.
The main checkout had 13 pre-existing status entries. The GUI worktree used
`c5364cc8ad2b0041ae97e9f3aefd9812f5ee62af` as its base.

The Julia 1.13.5 core suite passed with `Pkg.test(; allow_reresolve=false)`.
The focused rerun after adding session-level assertions used
`julia --startup-file=no --project=. test/test_session_configuration.jl` and
passed 202 assertions, including 12 for [graph publication](../../test/test_session_configuration.jl).
The tests cover Julia and rendered FGN declarations, matching owner roles, external
ports, exclusions, invalid endpoints and the size limit. An oversized document
produced a warning and left the session properties usable.

For Classic CPU WFS, the publisher read the installed application's
`rtc/application.conf` and `rtc/session.conf.in` with its declared node owners.
The Julia controller had 11 stages, 10 internal links, 21 inputs and 9 outputs.
Version 1 JSON used 3,742 bytes of the 65,536 byte budget. Its digest was
`7aab58e9508d074820556b3c31bfeda9d2b517aa059d337318533a263986a8d5`.
This is a configuration-time publication. Keep plain JSON and consider a
versioned compressed format with a decoded limit if a real configuration
exceeds the budget.

A private PipeWire registry test read that payload from a fixture session
endpoint. A Chromium fixture expanded and collapsed the same graph.
The live CPU session and browser on 8081 remained on their existing builds.
These checks cover software and simulated inputs only.
