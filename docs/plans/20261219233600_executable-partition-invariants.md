# Executable invariants for partition maintenance

Start with Ruby and RSpec. Describe the promises at the boundary between the planner, the executor and PostgreSQL. Reuse the existing RFCs for policy. Keep the checks independent of the production bucket walk, move counters and checkpoint decisions.

## Participants

Andrei Makarov (@amkisko)

## What to check

Fix the clock, configuration and input rows. Start with one date column, a non-null unique conflict key, no concurrent writers and retention disabled. Take observations from a fresh connection after committed steps.

1. Row preservation. Let V be the keys visible through the parent and D the keys in detached sources and staging. Count physical tables once. For every original key k, require `k in V or k in D` at each committed cut. After successful recovery require `count_V(k) = 1` and `count_D(k) = 0`. Compare the complete key multiset and payloads against the initial fixture for unique inputs. For fixtures with existing duplicates, check the destination-wins rule in [RFC 0010](../../rfcs/0010-keyset-rebalance.md) separately. A parent query can see the source child. A safe delete needs a surviving copy outside the rows being deleted.
2. Completion. Model the state as attached bounds, physical rows by table, checkpoint phase and signature, and lock owner. Catalog equality only answers whether the layout differs. For a successful, non-skipped native rebalance, also require no unfinished staging work, no stale checkpoint and restored visibility. For a fixed target, a further pass must preserve the layout and rows. A lock miss is a skip. With session locking, interrupt between commits. With transaction locking, observe the rollback boundary.
3. Routing. For each date x let `n(x) = sum(1[lo <= x < hi])` over target RANGE siblings excluding DEFAULT. Treat MAXVALUE as unbounded. Require nonempty intervals and `n(x) <= 1` everywhere. Within a fully filled active window require `n(x) = 1`. Preserve named occupants and check unique names. Beyond the window a permitted hole has `n(x) = 0`. DEFAULT can receive that key. Test that maintenance preserves it.

## Implementation and repeatability

The [test guide](../../spec/README.md#maintenance-invariants) gives the commands. The [hardening record](../issues/20261219233837_partition-maintenance-hardening.md) tracks the experiments and limits. For an integer window [a,b) with positive band width w and a <= x < b, the expected lower bound is `a + floor((x - a) / w) * w`. Clip the final upper bound to b. For retention preview, preserve all keys. For explicit retention apply, subtract exactly the keys of eligible archives. For composite list and hash routing, preserve complete keys including the branch discriminator and unmatched DEFAULT rows.

## Order of work

1. [Prevent deletion during default drain](../issues/20261219233434_default-drain-deletes-gap-row.md). Run the failing example before any change, then cover both lock modes, real duplicates and batches with routable and unroutable keys. Compare keys and physical locations after each pass. Prioritize this independently of planner work.
2. [Recover when the layout already matches](../issues/20261219233356_unchanged-layout-skips-recovery.md). Inject a failure after target creation and before restoring staged rows. Retry via the public entry point with a fresh catalog read. Extend to detach, partially moved batches, cleanup and mismatched signatures. Require either verified completion or an explicit safe stop.
3. [Check partial occupancy](../issues/20261219233143_partial-month-occupancy.md). Keep a small deterministic enumeration in the normal unit suite. Add adjacent and separated occupants, straddling bounds, MAXVALUE and heat counts just below and at the threshold. Compare membership on each interval between consecutive input and output endpoints, where it is constant. Replay minimized failures against PostgreSQL. Keep permitted future gaps as positive cases.
4. For each repair, require a failing regression before the fix, a passing rerun and the broader unit and integration suite. Keep the initial checks out of the runtime path. Use existing integration fixtures for SQL semantics. Reconsider a separate state model only if overlapping workers or crash schedules become impractical to enumerate in RSpec.

## Evidence and limits

The linked cases were reproduced on f5601cc with synthetic data. The layout probe found counterexamples in a finite domain. The database experiments independently checked routing, physical deletion and recovery. No production incidence, performance benefit or general proof follows. The initial scope excludes host writes, retention, hybrid backends, integer occupancy, hash, list and composite policies. Each needs its own preconditions before reusing a property.

[Runciman, Naylor and Lindblad](https://pure.york.ac.uk/portal/en/publications/smallcheck-and-lazy-smallcheck-automatic-exhaustive-testing-for-s-2/) describe enumerating inputs up to a bound and reporting counterexamples. That approach fits the small calendar domain. [Newcombe and colleagues](https://courses.cs.washington.edu/courses/cse452/23wi/papers/newcombe-et-al-use-of-formal-methods-at-amazon-web-services.pdf) report using TLA+ to explore system designs. A model that assumes independent source and destination tables would miss the deletion here. Keep SQL integration checks even if a model checker is introduced.
