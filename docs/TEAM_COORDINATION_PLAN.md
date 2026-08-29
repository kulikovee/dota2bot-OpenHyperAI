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
- **PUSH**: only on a **real, lasting man-advantage** — ≥2 enemies dead
  (`ADVANTAGE_MIN_DOWN`) and held for `ADVANTAGE_CONFIRM_SEC` (2s). The confirm
  window is the buyback proxy: a bought-back / instantly-respawned enemy pops
  `aliveEnemyCount` back up and cancels the push before it starts (enemy buyback
  is hidden from the bot API). A lone pickoff is **not** enough — the team keeps
  ganking for a second kill. Push lane is mid by default, boost sized to the lead.
- **Re-gank rule**: the instant the advantage drops below 2 (respawn/buyback),
  PUSH stops and the team returns to ganking.

**Hard precondition:** the coordinator engages *only* past 20:00 (turbo-adjusted)
**and** with all 5 allies alive. If any ally is dead — or before 20:00 — it stays
IDLE and bots use their own mode logic.

**Full phase priority when engaged** (each maps to an engine mode via a desire hook):

| Phase | Trigger | Drives |
|-------|---------|--------|
| **DISENGAGE** | bloodied (avg HP < 0.35) with no man-advantage | `mode_retreat` floor 0.8 |
| **DEFEND** | native defend desire ≥ 0.8 (base emergency) | `aba_defend` boost 0.9 |
| **SIEGE** | confirmed lead **and** finishing — a rax exposed (→ that lane) or mega/all-rax-down (→ mid) | `push_tower_*` boost 0.95 |
| **PUSH** | sustained 2-man lead, no done-lane to finish | `push_tower_*` boost 0.85–0.95, advances a lane with **towers still up** (mid-first) |
| **DEFEND (mega)** | our barracks down (enemy mega) + defend desire ≥ 0.5 | `aba_defend` boost — collapse to clear/counter |
| **ASSEMBLE** | an ally > 3500 from the group centroid | `team_roam` → move to centroid |
| **OUTPOST** | grouped, no pickoff, an outpost is takeable | `mode_outpost` amplify (only when it already wants it) |
| **GANK** | otherwise | `team_roam` shared target / rally |

**Interrupting a push:** while PUSH/SIEGE, enemies within `ENGAGE_RADIUS` (1600) of
the group stop the push — **1 enemy → GANK** him together; **2+ → FIGHT**, where the
coordinator *stands down* (no hooks) and each bot's own combat AI runs the teamfight
(the attack override already convergently focus-fires). Self-correcting: clear the
enemies and it resumes PUSH/SIEGE.

Notes: **ASSEMBLE drives `team_roam`, not `mode_assemble`** — the engine's assemble
mode only responds to *human pings* (`GetHumanPing`), so it's useless for bot-only
coordination. **OUTPOST only amplifies** `mode_outpost` when that mode already
found a takeable outpost (`res > 0`), so it never forces bots to an outpost that
isn't there. **SIEGE** reuses the PUSH hook (`GetPushLane`/`GetPushBoost`).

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

## Phase 2 — Regroup discipline

| Item | Status | Notes |
|------|--------|-------|
| **REGROUP phase** | ❌ removed | Superseded by the hard rule "coordinator off when any ally is dead." REGROUP activated *because* allies were dead, so it conflicted; bots now use their own retreat logic when down a man. |
| **Defend-together** — collapse on a threatened high-value building | ✅ `GetDefendLane()` | `DEFEND` phase when native `GetMostDefendLaneDesire ≥ 0.8` **and** all 5 alive; boosts `aba_defend.GetDefendDesire` on that lane to 0.9. |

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
| **Draft-aware win condition** | ✅ `ConfigureFromDraft()` | Self-configuring on the first plan after all 5 allies spawn. Because the 20:00 gate is now a hard floor, a deathball (≥2 pushers) only pushes *harder* (`PUSH_BOOST_BASE` 0.90), not earlier; scaling/split (≥2 splitters) groups *later* (25:00, 0.82); else defaults (20:00, 0.85). |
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
