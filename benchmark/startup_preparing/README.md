# RTC startup preparation package images

The baseline is PipeWireAORTC 0.7.35 at commit
`c147e265d09ba30547f028cbac717fa8e46cbd3c`. Prototype commit
`2cf4b62290c263bdd1fc7e7fb4d8247291da4347` contains the measured implementation
in [src/media_session/machine.jl](../../src/media_session/machine.jl).
The source was measured before and after the prototype commit, with identical
file checksums. [Provenance](provenance.tsv) records source and manifest
SHA-256 checksums and the ValSplit Git tree.

## Measurement

Both arms use the RTC lock from that commit, including Hsm 0.3.3
(`f576e2747a2b03cb335907c4bbbe578696cc8031`), PipeWireAO 0.9.6 and
PipeWireAO_jll 4.0.10+0. The sole lock override is ValSplit 0.1.3 from
`feeee092dc6eec72876cd595bf52e76954389de4`. Both arms load the same local copy of
that revision. The overlay retains ValSplit's original manifest version
field `0.1.2`. The source checkout's Project declares `0.1.3`, which is what
the load logs report. The native prefix comes from the JLL artifact
`b5a54eff79257332e4f793664180fd59e277f26d`.

Julia 1.13.4 ran on x86-64 Linux 6.12.117+deb13, AMD Ryzen 7 6800H
(`znver3`), with the stock sysimage, native CPU target, default optimization,
disabled startup file, and one default, one interactive and one GC thread.
Filesystem caches retained their normal host state. Other processes were
active during the measurements.

- Each image build starts with a new empty writable depot and a dependency-only
  cache fallback. The timed `Base.compilecache` call includes RTC's
  PrecompileTools workloads and native image generation and linking. The
  script checks that only RTC wrote new package cache files.
- Each startup sample uses a fresh process with `--compiled-modules=existing`
  and `--pkgimages=existing`. The script verifies that both the serialized
  cache and the mapped native image are from that sample's depot. Load time
  covers `import PipeWireAORTC`. Three separate timing boundaries capture
  import, clock and installed Machine construction including Boot, and nine
  acknowledgements. Julia's cumulative compile counters report compilation
  and recompilation within each boundary. The timings start inside Julia.
- The fixture uses the installed Machine configuration with a
  `Clocks.CachedNanoClock`, the production `complete!(machine, event)` entry
  point and nine `EffectCompleted{Nothing}` records. It checks effect order,
  session and epoch, serial, common deadline, and arrival at
  `:VerifyingAdmission` with the next `VerifyAdmission` ticket. This is a
  controller measurement with synthetic successful acknowledgements that
  ends before native admission.
- For warmed measurements, 100 warmup cycles precede 10,000 cycles. Each
  acknowledgement sample begins with a newly constructed and booted Machine.
  The ticket buffer is reused. The acknowledgement time and allocation
  counters cover ticket retrieval, completion construction, dispatch, and
  recording the ticket for the oracle. Oracle verification is outside both
  measured operations. Times are medians and allocation counts and bytes are
  extrema over those samples.

## Results

The six builds ran in alternating pair order. The baseline-1 startup sample
was repeated with the final script after adding the native-image check and
allocation counts. The results include that repeat. [Raw results](measurements.tsv)

The dated report compares the medians, paired differences and trace evidence.
[Preparation experiment](../../docs/validation/ticket-driven-preparing-20261206/README.md#package-image-comparison)

## Reproduce

Prepare two RTC checkouts at the baseline and prototype sources and a local
ValSplit clone containing the patch commit. Use a Julia depot already populated
with the lock's package sources and native artifacts, with the JLL prefix
selected as usual. Pass a new scratch directory. Each repetition flips the
order of the two arms.

```sh
julia --startup-file=no benchmark/startup_preparing/run_experiment.jl \
    /path/to/new-output-directory /path/to/rtc-baseline /path/to/rtc-prototype \
    /path/to/ValSplit.jl 3
```

The output directory contains a provenance table, the dependency seed log, individual
`.build.tsv`, `.startup.tsv` and diagnostic logs, and the image files for every
sample. GNU `size -A` reports the ELF `.text` bytes in the results.

## First acknowledgement compilation

A separate fresh process for each arm repeated sample 1 through the ninth
acknowledgement with `--trace-compile` and `--trace-compile-timing` enabled.
The prototype trace includes eight concrete `_issue!` specializations for
the successor tickets, totaling 73.6 ms. The baseline trace reports no
separate compilation of those signatures. Both traces report seven concrete
`EffectTicket` constructors. These diagnostic times come from separate runs.
[Successor compilation entries](cold_issue_specializations.tsv)
