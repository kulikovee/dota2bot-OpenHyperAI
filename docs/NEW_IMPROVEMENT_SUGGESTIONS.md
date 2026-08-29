# New Improvements — Plan & Sanity Checks

Each item below is restated as a scoped change, then **sanity-checked against the
current code** (what already exists, conflicts, API feasibility) so we build only
the real delta. Status legend: ✅ already exists · 🟡 partial · 🆕 new work ·
⚠️ conflict to resolve · ❓ needs clarification.

## Implementation status (done on branch `bots-improves`)

| # | What was done | Files |
|---|---------------|-------|
| 1A | already shipped (GANK/FIGHT on enemies near a push) | `aba_team_coordination.lua` |
| 1B | **reworked** push/siege: `ChoosePushLane` now advances lanes with **towers still up** (mid-first); SIEGE fires only when finishing — a rax exposed, or **mega (all enemy rax down) → mid**. Resolved the old "prefer rax-down lane" conflict. | `aba_team_coordination.lua` |
| 2 | glyph now fires on a **tier-3 at 80%** (other tiers still 36%) | `ability_item_usage_generic.lua:8350` |
| 3 | when **our** barracks are down (enemy mega), DEFEND triggers at a lower threshold (0.5) so the team collapses to clear/counter | `aba_team_coordination.lua` |
| 4 | rune pickup gate raised 50→200 so bots actually grab a rune they walked up to | `mode_rune_generic.lua:358` |
| 5 | retreat-until-75% now applies in **all phases** (was laning-only) via a per-bot latch | `mode_retreat_generic.lua` |
| 6 | **<25% HP forces retreat for everyone** (early return 0.95, no core exception) | `mode_retreat_generic.lua` |
| 7 | left as-is — `ConsiderHelpAlly()` already covers it | (no change) |
| 8 | names scanned, no change needed | (no change) |

**Not testable here (no Lua runtime)** — all of this needs an in-game lobby pass.
The detail/rationale for each remains below.

---

---

## 1. Stop pushing when enemies are near; don't push "done" lanes unless finishing

**1A — enemies near a push → gank/fight.** ✅ **Done.** Implemented in
`aba_team_coordination.lua`: during PUSH/SIEGE, `EnemiesNearTeam()` (within
`ENGAGE_RADIUS` 1600 of the group centroid) → **1 enemy = GANK**, **2+ = FIGHT**
(coordinator stands down, default combat AI runs the fight). No further work.

**1B — don't keep pushing a finished lane unless the team can close.** 🆕 ⚠️

- Requirement: if a lane's T1/T2/T3 are gone, only push it when the team is
  *ready to finish* — kill enemies under T4, then take T4 + ancient (or all lanes
  are done = mega-creeps, where **mid is preferred**).
- Sanity check — **existing logic already deprioritizes done lanes**:
  `aba_push.lua:440-456` halves a lane's score when its building tier is lowest,
  and halves again when `jmz.Utils.IsAnyBarracksOnLaneAlive(false, lane)` is false.
  `GetLaneBuildingTier(lane)` and `IsAnyBarracksOnLaneAlive` are available; mega =
  no enemy barracks alive on all lanes.
- Sanity check — **⚠️ direct conflict in our coordinator**: `ChoosePushLane()`
  currently *prefers* rax-down lanes (`J.IsT3TowerDown`), and **SIEGE** triggers on
  `AnyRaxExposed()`. That pushes exactly the "done" lanes this item says to avoid.
  This must be reworked, not layered over.
- Actual work:
  - Redefine **SIEGE** to fire only when *ready to finish* = confirmed 2-man lead
    **and** enemies are dead/pinned (so we can take T4 + ancient), not merely
    "a rax is exposed."
  - `ChoosePushLane()`: prefer a lane with buildings still standing (progress to be
    made); only choose a done lane when finishing or under mega-creeps → then mid.
  - Add a `MegaCreeps()` check (all enemy barracks dead) → force mid.
- Risk: lane-selection tuning; interacts with `aba_push`'s own scoring — verify we
  don't double-penalise.
- Acceptance: with an enemy rax down but their team alive, bots do **not** feed into
  T4; once the enemy team is dead, bots commit to T4 + ancient. Under mega-creeps,
  bots push mid.

## 2. Defend high-tier buildings together + glyph

**Glyph.** ✅ **Already exists.** `ability_item_usage_generic.lua:8321 UseGlyph()`
casts `ActionImmediate_Glyph()` when any T1–T4/base tower is <36% HP, visible, and
targeted by an enemy. Sanity-check caveats: it only fires for **all-bot teams**
(guards on `GetTeamMember(2..5):IsBot()`) and only from `GetTeamMember(1)`. Gap
(optional): allow glyph in mixed human/bot games.

**All allies collapse on a threatened T3/T4/rax/ancient.** 🟡 Partial. Our
**DEFEND** phase already boosts `aba_defend` when native `GetMostDefendLaneDesire ≥
0.8`. Gap: it's threat-generic, not specifically escalated for *high-tier*
buildings. Actual work: raise priority / widen the collapse when the threatened
building is T3+/rax/ancient (reliable via `GetTower`/`GetBarracks`/`GetAncient`).
Acceptance: an attack on our T3+/rax pulls all 5 alive heroes to it and glyph fires.

## 3. Lane-state push formation ❓ needs clarification

- Requirement as written: "if bot's line is destroyed, that line is preferable for
  push; if >2 lines destroyed, 1 support + 1 core hold ancient, 3 push mid."
- ❓ **Ambiguity:** "bot's line destroyed" = *our* tower gone on that lane? Pushing
  a lane where **we** lost towers isn't an offensive play — please confirm whether
  this is (a) a **defensive** desperation formation when we're getting mega-pushed,
  or (b) about **enemy** lanes.
- Sanity check: the "2+ lines lost → 1 sup + 1 core defend ancient, 3 push mid" is a
  clear **defensive** formation for a losing/mega state. Feasible: `J.IsCore`, lane
  building tiers, ancient location. But note it **conflicts with the coordinator's
  "all 5 alive / offensive" model** — this belongs in a *defensive* system (or a new
  low-HP-team phase), not the offensive coordinator. Decide placement after (a/b).
- Acceptance: deferred until clarified.

## 4. Pick up nearby runes ✅ likely already done

Sanity check: `mode_rune_generic.lua` already handles rune tracking and pickup
(`RUNE_STATUS_*`, `GetRuneSpawnLocation`, desire in `GetDesire`). Verdict: probably
**no work** — verify a bot passing a spawned rune actually detours for it; if the
existing desire is too low mid-objective, a small bump is the only likely change.

## 5. Retreat until healed to ≥75% ✅ mostly done

Sanity check: `mode_retreat_generic.lua:444` already gates re-engagement on HP:
`nReengageHP = bActivelyHealing and 0.6 or 0.75` — i.e. **0.75 unless actively
healing**. Verdict: the 75% rule effectively exists. Gap: confirm it means "keep
*retreating*," not just "don't attack," and that it isn't overridden by help-ally
(item 7). Likely tuning only.

## 6. Force retreat below 25% HP ✅ mostly done

Sanity check: retreat desire ramps with low HP; `mode_retreat_generic.lua:382` uses
`floorHP = IsCore and 0.25 or 0.35`. Verdict: low-HP retreat exists. Gap: confirm
that <25% yields a **near-max** retreat desire that beats combat/push in all modes
(a single explicit floor `if botHP < 0.25 then desire = high` would make it robust).

## 7. Help an attacked nearby ally ✅ largely done

Sanity check: `mode_team_roam_generic.lua:276 ConsiderHelpAlly()` already matches
most conditions — ally within 3500 & enemy within 1600 (nearby), `not IsGoingOnSomeone`
(not in another fight), `not (IsRetreating and desire>0.8)` (not retreating),
`GetHP(bot) ≥ GetHP(ally)` and `#allies+1 ≥ #enemies` (can survive), and it returns
the enemy to fight. Native `BOT_MODE_DEFEND_ALLY` also exists. Gaps: (a) the
"disable enemies to save the ally" part isn't explicit — could prefer casting a
stun/disable on the ally's attacker; (b) it's gated inside team_roam. Verdict:
mostly done; small enhancement for disables if desired.

## 8. Review updated team names 🆕 quick

Sanity check: `aba_team_names.lua` rosters scan clean at a glance (5-name teams, no
obvious blanks). Actual work: a pass for duplicate names across teams, empty
strings, and length vs `maxTeamSize`. Low effort, no runtime risk.

---

## Suggested order

1. **Resolve the 1B conflict first** — rework `ChoosePushLane`/SIEGE, since the
   current "prefer rax-down lane" contradicts the new requirement and any finish
   logic builds on it.
2. **Verify-and-close** 4, 5, 6, 7 (mostly a reading/tuning pass — may need zero or
   tiny changes; don't rebuild what exists).
3. **Clarify 3**, then place it in the right (defensive) system.
4. **Escalate DEFEND** for high-tier buildings (2), and the 8 names review.

## Cross-cutting sanity checks
- Every gate stays behind the coordinator's rules where relevant (past 20:00, all 5
  alive) — except items 5/6/7, which are **per-bot** behaviors and must work
  regardless of coordinator state.
- No Lua runtime here: all of this needs an **in-game lobby test**; use
  `bDebugMode` for coordinator phases.
- Watch item interactions: 5 (stay retreating) vs 7 (help ally) vs coordinator
  FIGHT — make sure a low-HP bot isn't pulled back into a fight by help-ally.
