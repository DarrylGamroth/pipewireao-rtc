# Installed GPI2 lifecycle after RTC PR 71

On December 9, 2026, two starts of the installed GPI2 CPU simulator configuration completed the native command sequence. Start returned Running, Stop returned Ready, and Quit returned Offline with shutdown confirmed. Separate Status requests confirmed Running after Start and Ready after Stop. The RTC used commit `ef13e972`, Hsm 0.3.4, Julia 1.13.4, the standard system image and strict package-image loading. Both runs used the same installation. [Native replies, process identities and package trees](receipts.json)

| Elapsed seconds | First run | Second run |
| --- | ---: | ---: |
| Service start request to systemd Ready | 9.889 | 8.416 |
| RTC process start to systemd Ready | 9.822 | 8.355 |
| RTC process start to first external native Ready Status | 11.035 | 9.398 |
| Start request to Running reply | 0.605 | 0.444 |
| Stop request to Ready reply | 0.674 | 0.366 |
| Quit request to Offline reply | 1.856 | 1.137 |

The service met the 10 s start-to-notification target in both runs. The public observer crossed 10 s once. It was armed before the start request, waited for the session locator, connected to its exact owner and incarnation, then timed the first successful Status reply. This includes the fresh client's discovery, connection and first-use costs. The service interval ends when the user manager receives the installed unit's Ready notification. Both measurements use the host monotonic clock.

The private PipeWire core carried a 1 Hz free-running software source. The simulator was publishing and the retained controller had reported Prepared before each start. Their startup and the package installation were outside the RTC timing interval. The RTC ran on CPU 13 and its parameter publisher on CPU 15. The GPI2 declaration and CPU placement match the December 8 default-admission comparison. Two observations on a shared host establish neither a latency distribution nor the timing effect of Hsm 0.3.4. [Previous timing conditions](../gpi2-default-admission-20261208/README.md)

Each command's native completion matched its operation, token, controller and endpoint incarnation. The controller primed on live frames with correction open. In the second run the RTC main PID wrote a stopped receipt with cleanup complete and no errors. The PID exited, its locator disappeared, and systemd reported both the RTC and its parameter publisher inactive with successful results. The simulator advanced from sequence 24 to 40 in the same acquisition generation, and the retained graph kept its process identity. Exit and cleanup were verified within 1.576 s of Quit submission. The manager returned zero for the process exit timestamp, so 1.576 s is an upper bound.

The first observation captured all native replies and successful RTC exit before the probe tried to read the cleanup ledger from an invocation subdirectory. Direct attachment stores that file in the unit runtime directory. The second run used the corrected path and verified the complete cleanup receipt. The teardown probe recorded the private core, simulator, retained graph, RTC and parameter publisher as inactive after each run. The RTC unit also starts a pupil-flux analysis service. For both runs, the user-manager journal records completed start and stop jobs for the same analysis service invocation.

This experiment exercised the installed command and reply path. The separate package-image and warmed allocation tests cover dispatch on this revision. [Dispatch verification](../session-owner-20261207/README.md#retirement-outcomes-and-package-image-dispatch)
