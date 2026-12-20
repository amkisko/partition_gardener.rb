# Partition maintenance under load

## Participants

Andrei Makarov (@amkisko)

## Decisions

Scope at 4152e25 covers planner, catalog, batch SQL, interrupted maintenance and the resulting plan report. No package changes. Rank the following candidates before changes.

1. Critical, observed. [Default drain](20261219233434_default-drain-deletes-gap-row.md) can delete the only copy. Check physical identity, mixed batches and payloads.
2. High, observed. [Matching layouts](20261219233356_unchanged-layout-skips-recovery.md) can hide populated staging. Test partial moves and stale phases before cleanup. Check standalone transaction boundaries under failure.
3. High, observed. [Partial occupancy](20261219233143_partial-month-occupancy.md) can invalidate plans. Test interval subtraction and fresh reads after writes.
4. Performance candidates from code inspection. Repeated searches in ZoneSegments and DateRange, per-slot catalog probes, repeated bucket discovery, and repeated diff and gap work in PlanReport. Measure these with a fixed date and synthetic catalog before accepting changes.

## Effects

Work ran from 2026-12-19 21:38 to 21:55 UTC on arm64 macOS, Ruby 4.0.2 and an isolated PostgreSQL 18.1 cluster. No external traffic or customer data. SQL fixtures and the local probe use synthetic identifiers only. No UI, service, authentication, deployment or learned model was changed.

The original gap reproduced in both lock modes. The first executor pass also caught a nested source and partial progress. The recovery tests first failed at three interruption points and on two unsafe checkpoint states. Further passes reproduced a premature outer commit, a rolled back checkpoint table, a half-detached source, catalog drift, stale post-apply bounds, archive overlap at rollover, an incorrect composite cursor and a query alias collision. Each received a regression before correction. All are observed with high confidence. Failure paths now preserve keys or stop before cleanup. The nonzero integer origin case initially returned bands 15 and 20 instead of 13 and 23. The corrected SQL and checks cover the truncated final band.

One batch still uses one SQL statement. A session now pays a transaction per detached source. An unchanged catalog also requires checking staging and, when enabled, the checkpoint. Measure lock duration on application data before setting a production budget. The bench below excludes these SQL costs.

## Planner pressure

Run the [testing commands](../../spec/README.md#planner-pressure) against the reference limits in [config](../../config/plan_pressure.json). Calibration returned 19 and 98 for the two known stage percentiles. A direct 64-day sample gave 4.516 ms planning, 1.684 ms rendering, 38.807 ms total wall and 38.764 ms process CPU. The nearest-rank p95 of ten calls is the maximum. Process lifetime RSS includes startup. CPU is the energy proxy. Storage growth for the in-memory fixture is zero files. Network is not_in_scope because the adapter is local.

The initial pressure target was 85 ms at 512 days, below the largest baseline sample. The following ten changes passed their primary limits. The durable query budget counts one catalog read plus one heat query per selected child. The adapter does not count table existence checks.

1. plan_ms p95 <= 85 at 512, <= 6 at 64. Replace nested occupancy searches with interval subtraction. 31 examples passed. Peak primary value at 512 days was 26.464 ms.
2. plan_ms p95 <= 30 at 512. Pass the current catalog row to tail classification. 31 examples passed. Peak primary value at 512 days was 21.38 ms.
3. queries <= 385 at 512, <= 49 at 64. Use the existing catalog snapshot instead of per-slot probes. 32 examples passed. Peak primary value at 512 days was 385 executions.
4. plan_ms p95 <= 30. Reuse the dedicated partition map for selecting heatmap sources. 32 examples passed. Peak primary value at 512 days was 17.026 ms.
5. plan_ms p95 <= 20. Consume windowed dedicated counts without a third name scan. 32 examples passed. Peak primary value at 512 days was 18.601 ms.
6. plan_ms p95 <= 20. Compile tail slot recognition once per date strategy. 32 examples passed. Peak primary value at 512 days was 10.735 ms.
7. plan_ms p95 <= 13. Reuse attached segments for gap detection in a plan report. 32 examples passed. Peak primary value at 512 days was 10.396 ms.
8. plan_ms p95 <= 13. Compare signature multisets without sorting both sides. 35 examples passed. Peak primary value at 512 days was 9.176 ms.
9. plan_ms p95 <= 12. Visit candidate heat buckets without allocating a dense date calendar. 33 examples passed. Peak primary value at 512 days was 9.877 ms.
10. plan_ms p95 <= 12. Parse exact ISO day bounds via Date.iso8601 and leave other formats alone. 35 examples passed. Peak primary value at 512 days was 8.576 ms.

Stop after ten cycles. The final gate passed twice and the remaining variation between repeat runs does not justify another timing pass. The raw series show noise, including cycles without an individual latency gain. Keep the simpler single-pass logic where it avoids repeated work. Do not infer database latency, production capacity or lower application energy from this probe.

## Samples

Round 0 is the baseline. Rounds 1 through 10 follow the changes above. Round 11 is a repeat. The proposal used rounds 9 through 11 with maximum times 1.15 rounded up, except exact query counts. Keep the tighter 12 ms planning limit at 512 days. Rounds 12 and 13 are acceptance runs before and after the input-order regression fix.

```text
round,days,plan_ms,render_ms,bytes,wall_ms,cpu_ms,queries,rss_bytes
0,64,4.41,0.929,28459,41.447,40.769,68,36945920
0,512,125.89,3.885,225315,763.008,704.891,516,40910848
0,512,83.837,3.862,225315,704.16,696.856,516,40239104
0,64,5.661,1.056,28459,41.691,41.124,68,36880384
0,64,5.078,0.851,28459,42.782,42.101,68,36995072
0,512,69.654,3.471,225315,694.446,692.613,516,40501248
1,64,4.352,0.794,28459,32.375,32.245,68,37208064
1,512,26.464,3.88,225315,261.58,260.965,516,40468480
1,512,22.788,3.526,225315,257.362,256.599,516,41140224
1,64,3.936,0.809,28459,31.079,31.065,68,36765696
1,64,3.711,0.831,28459,31.491,31.455,68,36651008
1,512,25.334,3.637,225315,260.039,259.518,516,39944192
2,64,4.21,0.945,28459,31.463,31.408,68,36749312
2,512,19.096,3.746,225315,215.305,214.86,516,41533440
2,512,21.38,3.678,225315,223.011,222.488,516,40648704
2,64,3.57,1.148,28459,30.759,30.69,68,36995072
2,64,4.613,0.765,28459,31.309,31.26,68,36798464
2,512,20.81,3.966,225315,220.647,220.049,516,40566784
3,64,3.468,0.534,28459,30.134,30.075,49,36765696
3,512,19.664,3.428,225315,217.273,216.63,385,40812544
3,512,21.253,4.236,225315,218.524,217.412,385,41369600
3,64,3.406,0.525,28459,30.613,30.55,49,36995072
3,64,3.562,0.545,28459,29.356,29.34,49,37044224
3,512,26.096,4.143,225315,227.075,225.632,385,40796160
4,64,3.388,1.665,28459,28.422,28.342,49,36700160
4,512,16.918,3.741,225315,197.264,196.89,385,40648704
4,512,17.026,3.9,225315,197.631,197.184,385,40730624
4,64,2.708,1.611,28459,26.257,26.241,49,36749312
4,64,2.847,1.683,28459,27.969,27.908,49,36880384
4,512,16.839,3.713,225315,196.263,195.936,385,40599552
5,64,2.682,1.912,28459,24.882,24.845,49,36765696
5,512,17.87,3.74,225315,184.863,184.136,385,40058880
5,512,17.47,3.799,225315,183.322,182.925,385,40157184
5,64,2.979,2.017,28459,25.462,25.393,49,36831232
5,64,2.746,1.704,28459,24.671,24.614,49,36749312
5,512,18.601,4.765,225315,186.339,184.635,385,40386560
6,64,2.357,1.309,28459,18.347,18.26,49,36487168
6,512,10.591,3.444,225315,130.977,130.685,385,38699008
6,512,10.58,3.526,225315,131.773,131.549,385,38748160
6,64,3.014,1.315,28459,19.26,19.259,49,36519936
6,64,2.393,1.136,28459,18.315,18.3,49,36405248
6,512,10.735,3.594,225315,134.361,134.093,385,38223872
7,64,2.593,0.605,28459,18.704,18.631,49,36601856
7,512,9.917,3.779,225315,128.35,127.945,385,37814272
7,512,10.396,3.699,225315,128.836,128.355,385,38191104
7,64,2.509,0.643,28459,18.488,18.465,49,36175872
7,64,2.697,0.585,28459,18.486,18.427,49,36356096
7,512,9.89,3.963,225315,128.008,127.645,385,37863424
8,64,2.396,0.574,28459,17.335,17.307,49,36667392
8,512,9.176,3.592,225315,120.462,120.242,385,37847040
8,512,9.159,3.51,225315,119.85,119.512,385,37748736
8,64,5.708,0.82,28459,25.175,24.042,49,36569088
8,64,2.682,0.477,28459,17.917,17.904,49,36651008
8,512,8.905,3.674,225315,121.451,120.808,385,37502976
9,64,2.315,0.483,28459,16.406,16.409,49,36421632
9,512,9.877,3.489,225315,119.462,119.214,385,37502976
9,512,8.848,3.766,225315,118.362,117.901,385,37830656
9,64,2.68,0.503,28459,17.892,17.837,49,36503552
9,64,2.624,0.561,28459,17.819,17.782,49,36339712
9,512,8.767,3.405,225315,118.896,118.598,385,37896192
10,64,1.099,1.8,28459,15.817,15.764,49,36552704
10,512,7.348,3.573,225315,104.356,104.22,385,38010880
10,512,8.576,3.483,225315,107.519,107.215,385,37748736
10,64,1.114,1.76,28459,15.609,15.59,49,36782080
10,64,1.134,1.885,28459,15.704,15.678,49,36601856
10,512,7.615,3.401,225315,106.723,106.504,385,37683200
11,64,1.123,1.595,28459,15.615,15.578,49,36569088
11,512,10.858,3.736,225315,112.203,111.969,385,37650432
11,512,7.873,3.288,225315,105.398,105.129,385,38125568
11,64,1.178,1.54,28459,14.993,14.959,49,36667392
11,64,1.391,1.879,28459,15.814,15.766,49,36536320
11,512,9.995,3.869,225315,108.906,108.623,385,37765120
12,64,1.235,1.843,28459,16.118,16.043,49,36421632
12,512,10.118,3.596,225315,108.23,108.046,385,38158336
12,512,9.895,3.541,225315,109.165,108.861,385,37601280
12,64,1.176,1.57,28459,15.838,15.774,49,36667392
12,64,1.202,1.776,28459,15.707,15.626,49,36421632
12,512,8.396,3.633,225315,106.065,105.736,385,37945344
13,64,1.006,1.3,28459,14.105,14.063,49,36438016
13,512,9.204,3.403,225315,102.173,102.003,385,37650432
13,512,9.119,3.2,225315,100.352,100.071,385,37240832
13,64,1.118,1.73,28459,14.57,14.557,49,36585472
13,64,1.074,1.289,28459,14.078,14.032,49,36569088
13,512,9.307,3.523,225315,102.057,101.752,385,38797312
```

## Concurrent writers

On 2026-12-20 the [rebalance probe](../../spec/README.md#rebalance-contention) ran against a disposable PostgreSQL 18.1 cluster on arm64 macOS with Ruby 4.0.2. The 100,000-row child occupied 105,635,840 bytes including 3,178,496 index bytes. The 1,000,000-row child occupied 1,055,842,304 bytes including 31,563,776 index bytes. The cluster used 128 MB of shared buffers and logged frequent WAL checkpoints. Network was not_in_scope because all connections used a local Unix socket.

Calibration returned 19 ms before maintenance and 98 ms during maintenance for the two known p95 values. A separate 100,000-row session trial measured 0.226 and 20.292 ms respectively, 3,271.822 ms maintenance wall time, 36.395 ms Ruby CPU and a 2,005.668 ms observed lock wait. Each measured process reported its own lifetime peak RSS. PostgreSQL CPU and RSS are outside those samples.

All 12 runs conserved the 6,600,000 original rows and 26,157 acknowledged inserts across the fixtures. For the million-row child, the longest insert in each run took 18.17 to 20.97 seconds with session locking and 45.81 to 49.13 seconds with transaction locking. The largest sampled writer lock wait was within 11 ms of the longest insert in each of those six runs. Even the slowest p95 for those runs was only 17.127 ms. Four synchronous clients can each have only one blocked statement at a time.

```text
round,rows,mode,before_n,before_p95_ms,before_max_ms,during_n,during_p95_ms,during_max_ms,observed_wait_ms,wall_ms,ruby_cpu_ms,ruby_rss_bytes,verified_rows
1,100000,session,176,0.221,0.98,389,18.381,1876.658,1864.61,3186.613,38.251,37011456,100565
1,100000,transaction,176,0.245,0.858,15,6163.996,6163.996,6162.366,6200.704,30.39,37732352,100191
1,1000000,session,178,0.233,3.165,7943,1.31,19162.172,19154.712,44936.194,484.286,39092224,1008121
1,1000000,transaction,152,0.264,1.857,404,17.127,49128.869,49123.778,50759.005,213.563,46399488,1000556
2,100000,transaction,165,0.275,0.7,12,3002.119,3002.119,2990.476,3033.043,15.453,36290560,100177
2,100000,session,158,0.2,0.88,331,1.008,1337.417,1333.384,2398.466,28.297,36470784,100489
2,1000000,transaction,155,0.283,1.861,409,11.616,48735.863,48731.26,50607.515,209.902,45809664,1000564
2,1000000,session,164,0.266,1.517,6882,1.228,20973.573,20968.565,43407.107,433.19,45137920,1007046
3,100000,session,167,0.254,0.839,347,0.925,1249.52,1237.879,2355.846,28.107,36454400,100514
3,100000,transaction,159,0.263,0.807,12,2850.166,2850.166,2844.423,2882.435,16.955,36503552,100171
3,1000000,session,161,0.299,1.602,7020,1.273,18169.16,18158.372,41260.2,450.861,44384256,1007181
3,1000000,transaction,162,0.209,1.666,420,5.82,45807.203,45803.651,47390.823,202.927,45744128,1000582
```

These runs exercise inserts through the parent into an unaffected child. They do not measure writes to the moving range, application timeouts or the behavior of arbitrary triggers. The separate recovery tests inject SQL errors at selected boundaries and replay committed work. They do not kill processes at every instruction.

## Planner recheck

The 512-day plan p95 reached 13.544 ms once against the 12 ms reference on the same runner class. A fresh gate after stopping PostgreSQL passed at 10.831, 10.799 and 10.753 ms. The two query counts remained 49 and 385. The limits are unchanged.

## Next

- Publish `0.3.11` (`make release` after commit and a clean tree). Hosts that ran earlier maintenance should [check historical keys on upgrade](../operations.md#check-historical-gaps-on-upgrade).
- Before adopting any planner limits on another runner class, [calibrate there](../../spec/README.md#planner-pressure). The local reference file covers planning and rendering only. No application write budget was set.

## Source

- [Executable properties](../plans/20261219233600_executable-partition-invariants.md)
