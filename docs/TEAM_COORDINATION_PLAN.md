# Team Coordination — Improvement Plan

Roadmap for extending the shared 5-man coordination system. Each item is scoped
to reuse the existing blackboard and desire-hook pattern, so nothing here needs a
new engine mode.

## Core loop (shipped)

The whole team runs one shared plan. Nothing engages before **turbo-adjusted
20:00** — the entire coordination layer is late-game only.

```
        all 5 enemies alive            man-advantage (an enemy is dead)
IDLE ───────────────────────► GANK ───────────────────────────────► PUSH
  ▲   (only if all 5 allies    │  focus the most important reachable   │  push
  │    alive, else IDLE)       │  enemy hero, group up, force a kill    │  mid
  │                            ◄───────────────────────────────────────┘
  └───────────────────────  all 5 enemies alive again → stop push, re-gank
```

- **GANK**: all 5 enemies up → the team collapses on the highest-value reachable
  enemy hero (`J.ScoreEnemyTarget`, which already weights `HeroTargetPriority`).
  Requires all 5 allies alive to commit.
- **PUSH**: as soon as we have a man-advantage (any enemy dead), the team pushes
  **mid by default** while the advantage lasts. Drops back to IDLE if we fall
  below 3 alive.
- **Re-gank rule**: the instant all 5 enemies are alive again, PUSH stops and the
  team returns to ganking. Decision is level-triggered on live alive-counts, so
  it is stable without edge tracking.

Two guard phases sit above the loop, evaluated in priority order each tick:
**REGROUP** (thin & outnumbered → pull home) outranks everything, then **DEFEND**
(a base emergency → collapse on the threatened lane), then GANK / PUSH / IDLE.

**Files / hooks:**
- `bots/FunLib/aba_team_coordination.lua` — the blackboard (`X.GetPlan`,
  `X.GetGankTarget`, `X.GetPushLane`, `X.GetPushBoost`, `X.ShouldRegroup`); one
  Lua VM per team makes `state` shared.
- `mode_team_roam_generic` — GANK sets the shared target, ~0.9 desire.
- `aba_push.GetPushDesire` — PUSH boosts the chosen lane to the sized floor.
- `mode_retreat_generic` — REGROUP raises the retreat floor.

**Roshan is intentionally out of scope** for the coordination layer.

## Design principles

1. **One blackboard, many readers.** New behaviors add a `phase` (or a parallel
   `objective` field), never per-bot duplicated decision logic.
2. **Bias, don't force.** Desire hooks stay below self-preservation (retreat,
   AoE-dodge) so bots never suicide to hold formation.
3. **Reuse `J`/`global_cache` helpers.** Scoring, lane choice, and unit queries
   already exist — the blackboard orchestrates them, it doesn't re-implement them.
4. **Right altitude.** Prefer generalizing the state machine over special-casing
   individual heroes or modes.

---

## Phase 1 — Sharpen gank & push (SHIPPED)

Make the two core phases smarter without adding new objectives. (No Roshan.)

| Item | Status | Notes |
|------|--------|-------|
| **Gank multiple targets** — kill the next-best after a kill | ✅ implicit | Level-triggered re-pick every 0.2s already walks down the priority list; first kill flips to PUSH per the core loop. |
| **Rax-aware lane** — divert to a lane whose tier-3 is down, else mid | ✅ `ChoosePushLane()` | Uses `GetTower(enemyTeam, TOWER_*_3) == nil`. |
| **Advantage sizing** — bigger lead pushes harder | ✅ `PushBoostFor()` | Floor scales `0.85 → 0.95` with `allyAlive - enemyAlive`. |
| **Gank commit threshold** — don't chase an out-of-reach target | ✅ `MIN_GANK_SCORE` | `PickFocusTarget` returns nil below threshold → team falls back to normal roam. |
| **Gank rally point** — pull the group toward mid when no target | ✅ `GetGankRally()` | Fallback desire (0.5) + `Action_MoveToLocation` to mid lane front in `mode_team_roam`. |

**Acceptance:** in a test lobby, a 5v4 leads to a mid push; when the dead enemy
respawns (5v5) the team disengages and re-groups to gank rather than diving the
tier-2/3 tower.

## Phase 2 — Regroup discipline (SHIPPED)

| Item | Status | Notes |
|------|--------|-------|
| **REGROUP phase** — thin & outnumbered late game → pull home | ✅ | `ShouldRegroup()` + `REGROUP_DESIRE` floor in `mode_retreat_generic`. Triggers when `allyAlive < 3` and outnumbered. |
| **Defend-together** — collapse on a threatened high-value building | ✅ `GetDefendLane()` | `DEFEND` phase when native `GetMostDefendLaneDesire ≥ 0.8`; boosts `aba_defend.GetDefendDesire` on that lane to 0.9 so the whole team rotates. |

Acceptance: after the team drops from 5 to 2 alive, no bot walks alone into the
enemy-held lane; desire routes them to fountain/base until the count recovers.

## Phase 3 — Fight quality (partially SHIPPED)

| Item | Status | Notes |
|------|--------|-------|
| **Shared focus-fire** — all 5 commit to the gank target | ✅ `GetFocusTarget(bot)` | Attack override prefers it over per-bot `GetBestTeamTarget`; per-bot 1600 range guard so out-of-range bots don't abandon closer targets. Applies to every hero (`USE_FOCUS_FIRE_ATTACK`). |
| **Rally formation** — cores hold behind, supports screen the front | ✅ | During the gank rally, cores offset 700 toward fountain; supports rally at the mid front. |
| **Full formation** — hold shape during pushes/fights | ⏳ deferred | Each combat mode owns its own positioning; a global override is broad/risky. |
| **Initiation ownership** — one designated initiator; others hold until it lands | ✅ conservative v1 | `ShouldHoldForInitiation(bot)`; see below. |

**Initiation ownership (v1) — deliberately conservative.** The value is in
*gating* four bots to hold until the fifth commits, and that gate is what most
often breaks bot fights, so v1 is built to fail open and be trivially killable:

- **Detect initiators** — reuses `J.CanBlinkDagger(ally)` (blink dagger ready).
  Blink is the canonical initiation tool; named-ult detection is a future add.
- **Prime one** — the blink-ready ally nearest the shared target within
  `INIT_RANGE` (1400) → `state.initiator`.
- **Gate release (fail-open)** — non-initiators hold at a 900-unit standoff during
  the `team_roam` approach. The hold *latches released* the instant the initiator
  gets within `INIT_ENGAGE_DIST` (700) **or** `INIT_HOLD_SECONDS` (2.5s) elapses
  **or** no blink-ready ally is in range — so it can never leave the team passive.
  Kill switch: `ENABLE_INITIATION_HOLD = false`.

**Known limitation:** the hold only bites while `team_roam` controls the bot (the
approach). Once a bot flips to attack mode it fights normally — suppressing
attack-mode engagement during the hold is the next increment, and is intentionally
left out of v1 to keep the blast radius small.

## Phase 4 — Strategic layer (SHIPPED)

| Item | Status | Notes |
|------|--------|-------|
| **Draft-aware win condition** | ✅ `ConfigureFromDraft()` | Self-configuring: on the first plan after all 5 allies spawn, classifies the lineup. Deathball (≥2 pushers) → `GATE_TIME` 15:00, `PUSH_BOOST_BASE` 0.90; scaling/split (≥2 splitters) → 25:00, 0.82; else defaults (20:00, 0.85). No external hook needed. |
| **Smoke-gank** | ✅ already covered | The existing `item_smoke_of_deceit` AI already fires `HIGH` in `BOT_MODE_TEAM_ROAM` with ≥2 grouped allies and no enemy near — exactly the GANK-rally state. A dedicated phase would duplicate it. |

The archetype tables (`PUSHER_HEROES` / `SPLIT_HEROES`) live at the top of
`aba_team_coordination.lua` and are the main knob for tuning draft awareness.

---

## Sequencing & tunables

Phases 1–4 are shipped except **initiation ownership** and **full formation**
(Phase 3), which are deferred with specs above.

Thresholds live at the top of `aba_team_coordination.lua`
(`GATE_TIME`, `FOCUS_RANGE`, `MIN_PUSH_ALLIES`, `PREFERRED_LANE`, `DEFEND_THREAT`,
`PUSH_BOOST_BASE/STEP/MAX`, `FOCUS_SHARE_RANGE`). `GATE_TIME` and
`PUSH_BOOST_BASE` are defaults that `ConfigureFromDraft()` may shift once at match
start based on the lineup.

## Testing

Every phase requires an **in-game custom-lobby test** — desire interactions only
surface at runtime. The blackboard already logs phase transitions: set
`bDebugMode = (1 == 1)` at the top of `aba_team_coordination.lua` and the match log
(`console.<matchid>.log`) shows `IDLE→GANK→PUSH→REGROUP→…` with alive counts.
