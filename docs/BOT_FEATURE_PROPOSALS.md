# Bot Behavior Improvements — Implementation Proposals

Design doc for **new features / behavior fixes** to make the bots play better. Distinct from [`IMPROVEMENT_PLAN.md`](IMPROVEMENT_PLAN.md) (code-quality debt); this is about *what the bots do*. Each item: **observed problem → root cause (with `file:line`) → proposed design → algorithm → files to touch → acceptance criteria → risk → test plan.**

Grounded in a read of the current code. All of these need **in-game verification** (hot-reload) — only the user can run matches.

## Priority summary

| # | Feature | Player-visible win | Effort | Risk | Status |
|---|---|---|---|---|---|
| 1 | Fix ward-placement stall (cliff spots) | Bots actually place wards | S–M | Low | ✅ implemented |
| 2 | Predictive / earlier retreat | Bots stop dying mid-flee | M | Med (needs tuning) | ✅ implemented (tune) |
| 3 | Global mode hysteresis (anti-thrash) | No more back-and-forth jitter | S | Med | ✅ implemented (3 modes) |
| 4 | Guaranteed 3-core / 2-support draft | Sane team comps | S–M | Low | ✅ implemented |
| 5 | Misc discrepancies to audit | Various | — | — | ✅ audited (2 bugs fixed) |

> **Implemented on the current baseline this session** (a prior working-tree reset removed the earlier P0/P1/P2 edits; these four features are self-contained and don't depend on them). **All need an in-game smoke-test**; #2 and #3 need live tuning of their constants. See per-item "Implementation" notes and the [test checklist](#implementation--test-checklist).

---

## 1. Ward placement stall — bot stands still near the spot, never plants

### Problem
A bot walks toward a ward spot and just **stands there**, never planting.

### Root cause
`FunLib/aba_ward_utility.lua:16` — `WARD_POSITION` are **cliff** spots (`RADIANT_CLIFF_LEFT`, etc.), which are **not pathable** (you can't stand on the cliff). In `mode_ward_generic.lua:94` `Think()`:

```lua
if GetUnitToLocationDistance(bot, hTargetSpot.location) <= nObserverWardCastRange then   -- 500
    ... cast ...
else
    bot:Action_MoveToLocation(hTargetSpot.location)   -- walk toward the cliff
end
```

The hero pathfinds to the **nearest reachable point below the cliff**, which can be **> 500** units from the cliff location. So the range check never passes, and every frame it re-issues `Action_MoveToLocation` to an unreachable point → **it stops moving (already as close as it can get) and never casts.** There is no stuck-detection, no timeout, and no separate "stand here to cast onto there" approach point.

### Proposed design
Two complementary fixes:

**(a) Cast-from-approach + stuck detection (minimal, robust).** A ward's cast *range* (500) is measured to the target **location**, and the hero does **not** need to path onto it. Track approach progress; once the bot is as close as it's going to get (movement stalled) and within a generous plant radius, plant anyway.

```
-- in Think(), when moving toward hTargetSpot:
local d = GetUnitToLocationDistance(bot, hTargetSpot.location)
if d <= nObserverWardCastRange then
    plant()                       -- normal case
elseif d <= WARD_PLANT_MAX (e.g. 500) then
    plant()                       -- in range, just not standing on it
else
    -- approach; detect stall
    if bot._wardApproach and abs(bot._wardApproach.lastDist - d) < 20 then
        bot._wardApproach.stallTicks = bot._wardApproach.stallTicks + 1
    else
        bot._wardApproach = { lastDist = d, stallTicks = 0 }
    end
    if bot._wardApproach.stallTicks > STALL_LIMIT (e.g. ~1.5s worth) then
        if d <= WARD_STALL_PLANT_SLACK (e.g. 700) and IsLocationVisible/passable near bot then
            plant()               -- close enough & stuck -> plant from here
        else
            abandon spot (hTargetSpot=nil; debounce this spot ~10s) -- unreachable, try another
        end
    else
        bot:Action_MoveToLocation( nearestPassableApproach(hTargetSpot.location) )
    end
end
```

**(b) Precomputed pathable approach points.** Give each `WARD_POSITION` an explicit `approach = Vector(...)` — a pathable stand-point within 500 of the cliff — and move to `approach`, but cast onto `location`. This is the "correct" long-term fix (deterministic, no stall heuristics) but requires finding good approach coords per spot in-game.

**Recommendation:** ship (a) first (works for all spots immediately), add (b)'s `approach` coords opportunistically as you verify each spot.

### Files
`bots/mode_ward_generic.lua` (Think), `bots/FunLib/aba_ward_utility.lua` (spot table + optional `approach`, a `nearestPassableApproach` helper using `IsLocationPassable`).

### Acceptance criteria
- A bot assigned to ward reaches a spot and **plants within ~3 s**, or abandons it and tries another, never idling >2 s.
- No regression: wards still respect separation / true-sight / debounce.

### Risk
Low. Worst case a ward plants a bit off the exact cliff pixel. Guard the "plant from stall" slack so it doesn't drop wards in the open.

### Test
Force a support to ward (clear other desires), watch all 6 spots; confirm plant or clean abandon at each; check Turbo timing.

---

## 2. Retreat too late — bots keep fighting, then die while running

### Problem
In a fight, bots **commit too long**, start retreating only when HP is already low, and die mid-flight (slowed/focused).

### Root cause
Retreat is **reactive to current HP**, not **predictive of incoming burst**:
- `mode_retreat_generic.lua` estimates incoming damage for **creeps** (`:278`), **towers** (`:96`), **illusions/golems/eidolons** (`:468–486`) — but **not for enemy heroes'** projected burst/DPS. The main desire (`:363+`) is a function of current HP/mana + nearby-enemy count.
- There's **no commitment hysteresis**: once fleeing, the bot can flip back to attack next frame (see #3), losing the distance that would have saved it.
- Attack / team-roam desire stays high during a fight, so retreat only wins after HP has already cratered.

### Proposed design
A **projected time-to-die (TTD) trigger** feeding an **earlier, decisive** retreat, plus commitment.

**2a. Incoming hero-burst estimate.** Add `J.GetIncomingHeroDamage(bot, horizon)` — sum, over enemy heroes within ~1200 that are targeting/chasing the bot, of `GetEstimatedDamageToTarget(false, bot, horizon, DAMAGE_TYPE_ALL)` (autoattacks) **plus** a ready-nuke estimate (their key nukes off cooldown × a coefficient). Reuse the existing per-unit pattern already used for creeps.

**2b. TTD trigger in retreat `GetDesireHelper`.**
```
local horizon = 3.0
local incoming = J.GetIncomingHeroDamage(bot, horizon)                -- 2a
local effHP    = bot:GetHealth() + bot:GetHealthRegen()*horizon
                 + shields/BKB-adjust
local projectedHP = effHP - incoming
if #nEnemyHeroes >= 1 and not bWeAreStronger then
    -- retreat BEFORE the burst lands, scaled by how lethal it is
    local ttdDesire = RemapValClamped(projectedHP / bot:GetMaxHealth(),
                                      0.35, 0.0, BOT_MODE_DESIRE_HIGH, J.DESIRE_EMERGENCY_RETREAT)
    if projectedHP < bot:GetMaxHealth()*0.35 then return ttdDesire end
end
```
Key idea: trigger on **projected** HP after 3 s of their damage, so the bot leaves while it still has the HP/time to escape.

**2c. Commitment (works with #3).** When retreat wins, lock it for a short hold (e.g. `bot._retreatUntil = DotaTime()+1.0`) so it doesn't flip back to attack and turn around. Cancel early only if clearly safe (no enemies within 1200 / became stronger).

**2d. Role-aware aggressiveness.** Squishy cores/supports should use a higher `projectedHP` threshold (leave earlier); tanky initiators lower (can stay). Gate via `J.IsCore` / `Role.IsDurable` / effective-HP.

### Files
`bots/FunLib/jmz_func.lua` (`GetIncomingHeroDamage`, maybe `GetEffectiveHP` reuse), `bots/mode_retreat_generic.lua` (TTD branch + commitment), possibly `mode_attack`/`team_roam` to respect the retreat lock.

### Acceptance criteria
- In a losing 1v2+, the bot starts retreating at **~50–60% HP** (before burst), not 20%.
- Fewer deaths with the "died while retreating" pattern.
- Doesn't over-retreat when winning (`bWeAreStronger`) or when it has an escape/immortality buff (existing guards at `:132` stay).

### Risk
Medium — too-eager retreat makes bots passive / lose lanes. **Tune the horizon (3 s) and 0.35 threshold in-game.** Keep it gated on `not bWeAreStronger` and enemy-present so it doesn't fire while safe.

### Test
1v2 and 2v3 skirmishes; measure HP-at-retreat-start and deaths-while-retreating before/after. Watch for over-passivity in even lanes.

---

## 3. Global mode hysteresis — stop the back-and-forth jitter

### Problem
Bots visibly **jitter**: flip between modes / run back-and-forth between two points.

### Root cause
Mode selection is a per-frame argmax over independent `GetDesire()` values. When two modes are near-equal, the winner **alternates every frame** → opposite move orders → back-and-forth. Per-mode sticky timers exist (push objective lock `aba_push.lua`, team-roam target lock, roam gank hold) but there is **no global "prefer the mode I'm already in"** bias. (The only active-mode bonus is roam's fountain case, `mode_roam_generic.lua:92`.)

### Proposed design
A tiny, centralized **hysteresis bonus**: the currently-active mode gets a small desire bump so a challenger must *clearly* exceed it to take over. Two options:

**3a. Central helper (opt-in per mode).**
```lua
-- jmz_func.lua
J.MODE_HYSTERESIS = 0.06
function J.ApplyModeHysteresis(bot, thisMode, desire)
    if bot:GetActiveMode() == thisMode and desire > BOT_MODE_DESIRE_NONE then
        return desire + J.MODE_HYSTERESIS      -- "incumbency bonus"
    end
    return desire
end
```
Wrap the final `return` of each mode's `GetDesire` (like `CapForLanePush` already wraps team-roam). Start with the thrash-prone movement modes: farm, roam, team-roam, push, defend, laning. **Do not** apply to retreat (it must be able to take over instantly).

**3b. Switch-margin + min-dwell (stronger).** Track `bot._modeState = {mode, since}`. Only allow a switch if the challenger beats the incumbent by `SWITCH_MARGIN` (e.g. 0.08) **or** the incumbent has held for `MIN_DWELL` (e.g. 0.75 s). This directly kills 1-frame flips. Slightly more code but more robust.

**Recommendation:** 3a first (trivial, low-risk), measure; escalate to 3b if jitter persists.

### Files
`bots/FunLib/jmz_func.lua` (helper + constant), each `mode_*_generic.lua` `GetDesire` return (one-line wrap), `aba_push`/`aba_defend` bids.

### Acceptance criteria
- No visible per-frame mode flip / back-and-forth when idle or between two objectives.
- Emergency retreat still overrides instantly (excluded from hysteresis).

### Risk
Medium — too much hysteresis makes bots sluggish to react. Keep the bonus small (≤0.08) and exclude retreat/panic-defend. Verify bots still respond promptly to ganks.

### Test
Observe an idle mid-game bot near two objectives; confirm it commits instead of oscillating. Confirm gank response latency unchanged.

---

## 4. Guaranteed 3-core / 2-support draft

### Problem
Team comps aren't reliably **3 cores + 2 supports**.

### Root cause
Positions are *structurally* 3+2 (`aba_role.lua` `RoleAssignment = {1,2,3,4,5,…}`; lanes via `AlignLanesBasedOnRoles`, `hero_selection.lua:1085`), and `GetPositionedPool` (`:214`) screens per position. **But** role-fit isn't *validated after the pick*: the fallbacks — `GetRandomAvailableHero` (`:733`), the weak-hero cap, thin-pool re-merge (`:247`) — can drop an **off-role** hero into a slot (e.g. a support-only hero into pos 3, or a greedy carry into pos 4), so the *effective* comp drifts from 3+2.

### Proposed design
Make composition an **explicit post-condition**, enforced at pick time.

**4a. Role classes.** Define `IsCoreHero(name)` / `IsSupportHero(name)` from `aba_hero_roles_map` (carry/mid/offlane vs hard/soft support). A hero may qualify for both; classify by its *dominant* role weight.

**4b. Composition target + validation.** Keep a per-team tally `{cores=0, supports=0}` as picks land. Target = 3 cores (pos 1/2/3) + 2 supports (pos 4/5). In `PickHeroForBotSlot` (`:710`), after scoring:
```
local need = (i <= 3) and 'core' or 'support'
local candidates = filterByRole(scored, need)             -- prefer role-correct
if #candidates == 0 then candidates = scored end          -- last resort
pick = SelectTopWithFuzz(candidates)
-- final guard: if this pick would violate the 3/2 target given remaining slots, re-pick
```
Also enforce the counts globally: if 3 cores are already picked, remaining bot slots **must** pick supports, and vice-versa — so a thin pool can't produce 4 cores / 1 support.

**4c. Respect humans.** Count human picks toward the tally first, then fill bots to reach 3/2 (or best-effort if humans over-stack one class — surface via existing role chat).

### Files
`bots/hero_selection.lua` (`PickHeroForBotSlot`, tally, validation), `bots/FunLib/aba_role.lua` / `aba_hero_roles_map.lua` (`IsCoreHero`/`IsSupportHero` dominant-role classifier).

### Acceptance criteria
- All-bot team **always** drafts exactly 3 core-class + 2 support-class heroes across positions 1–5.
- Mixed teams fill toward 3/2 given human picks.
- No hard failures when a role pool is thin (graceful best-effort + log).

### Risk
Low. Mostly draft-time logic; no runtime behavior change. Verify no infinite re-pick loop (cap attempts, fall back).

### Test
Run 5+ all-bot drafts; confirm 3/2 every time. Force a thin pool (many bans) and confirm graceful fill. Mixed human+bot: human picks 2 cores → bots fill 1 core + 2 supports.

---

## 5. Other discrepancies — audited

- **✅ FIXED — defend creep-weighting always-wrong (real bug).** `aba_defend.lua` `ShouldDefend` used `({string.find(name, "X")}) ~= nil`; a table constructor `{...}` is **always non-nil/truthy**, so the `siege`+`not upgraded` guard was always false and the next branch (`upgraded_mega`) always true → **every enemy creep was weighted 0.6 (mega-creep)** instead of 0.2. Bots massively over-defended normal creep waves. Fixed all 9 occurrences in `ShouldDefend` + `WeightedEnemiesAroundLocation` to `string.find(...) ~= nil` / `== nil`. **Behavior change — verify bots no longer over-react to plain creep pushes.**
- **✅ FIXED — `FindAllyWithName` ignored the name (`utils.lua`).** Same `({string.find(...)})` always-truthy idiom → returned the first valid ally regardless of name. Currently **unused** (dead code); fixed defensively to `string.find(...) ~= nil`.
- **Left as-is — Ward desire × HP scaling** (`mode_ward_generic.lua` wraps `RemapValClamped(J.GetHP(bot)*res, …)`). Judgment call: warding while hurt walks a low-HP support into fog; the HP damping is defensible. Not changed.
- **Left as-is — `spiderling`/`spiderlings` mismatch.** The plural at retreat `:467` never matches the real unit (`npc_dota_broodmother_spiderling`), but it lives in `X.GetUnitDesire`, which is **commented out / not called** — doubly dead. Not worth touching without in-game need.
- **Watch — hysteresis (#3) × per-mode locks.** #3 was applied only to farm/roam/team-roam (push/defend keep their own sticky logic), so combined over-stickiness is unlikely; re-check in-game.
- **Watch — retreat pathing direction.** Confirm retreat moves toward the safe/fountain side, not back through the enemy (a "died while retreating" cause independent of #2's timing). Movement is largely Valve-default; revisit if #2 alone doesn't resolve it.

---

## Implementation — test checklist

What was actually changed this session, the tuning knobs, and what to watch in-game.

### #1 Ward stall — DONE
- **Files:** `mode_ward_generic.lua` (new `ApproachWardSpotOrAbandon` + it replaces both `Action_MoveToLocation(hTargetSpot.location)` fallbacks), `FunLib/aba_ward_utility.lua` (both spot pickers now skip spots whose `unreachable_until` is in the future).
- **Behavior:** if the bot can't get closer to a spot for `WARD_APPROACH_STALL_TIME` (2.0 s) and is still out of cast range, it marks the spot `unreachable_until = now + 15 s` and drops it, so it tries another spot or moves on instead of idling.
- **Knobs:** `WARD_APPROACH_STALL_TIME` (2.0), `WARD_UNREACHABLE_DEBOUNCE` (15).
- **Watch:** support reaches a spot and plants within ~3 s, or cleanly abandons; never idles >2 s at a spot. If *all* curated spots turn out unreachable, add pathable `approach` coords per spot (design option (b)).

### #2 Predictive retreat — DONE (needs tuning)
- **Files:** `FunLib/jmz_func.lua` (`J.GetIncomingHeroDamage(bot, horizon)`), `mode_retreat_generic.lua` (projected-HP branch inserted just before the general HP model).
- **Behavior:** sums estimated incoming damage over `horizon = 3 s` from enemy heroes attacking/chasing/in-range; if `projectedHP < floor` (core 0.25, non-core 0.35) and we're `not WeAreStronger`, returns HIGH→ABSOLUTE. Fires *before* HP craters.
- **Knobs:** `horizon` (3.0), `floorHP` (0.25 core / 0.35 non-core), threat radius (1400) in the estimator.
- **Watch:** losing 1v2+ → retreat starts ~50–60% HP, not 20%. **Risk: over-passivity** — if bots abandon even lanes/winnable fights, lower the floors or raise the horizon requirement. Confirm tanky initiators aren't yanked out of fights they should tank (they use the 0.25 core floor).

### #3 Mode hysteresis — DONE (3 modes)
- **Files:** `FunLib/jmz_func.lua` (`J.MODE_HYSTERESIS = 0.06`, `J.ApplyModeHysteresis`), wrapped the final `GetDesire` return of `mode_farm`, `mode_roam`, `mode_team_roam`.
- **Behavior:** the currently-active mode among these three gets +0.06, so a rival must clearly beat it to steal control — kills 1-frame flip-flopping. Retreat is intentionally NOT wrapped (must preempt instantly).
- **Knobs:** `J.MODE_HYSTERESIS` (0.06). **Watch:** less back-and-forth when idle/between objectives; if bots feel sluggish to react, lower it. If jitter persists between *other* modes (push/defend/laning), extend the wrap there, or upgrade to design 3b (switch-margin + min-dwell).

### #4 3-core/2-support draft — DONE
- **Files:** `hero_selection.lua` (`PickHeroForBotSlot`): after scoring, slots 1–3 keep only core-class candidates (`IsCarry` or *not* pure-support, so offlane durables count), slots 4–5 keep only supports; falls back to the full list only if the role-filtered pool is empty.
- **Behavior:** all-bot drafts should now be exactly 3 cores + 2 supports across positions.
- **Watch:** run several all-bot drafts, confirm 3/2 every time (the pick log prints `(core)`/`(support)` per slot). Confirm no failures with heavy bans (graceful fallback). The rare `GetRandomAvailableHero` fallback path (`:733`, `:739`) still uses the position pool — tighten later if a stray off-role pick slips through.

---

## Suggested rollout order

1. **#1 ward fix** — isolated, high visible value, low risk.
2. **#4 draft comp** — draft-time only, no runtime risk.
3. **#3 hysteresis (3a)** — one-line-per-mode, measure jitter.
4. **#2 predictive retreat** — highest gameplay impact but needs the most tuning; do last so it can be tuned against an otherwise-stable baseline.
5. **#5 audits** — opportunistic, each behind its own in-game check.

Each ships behind a hot-reload smoke-test. Keep changes small and reversible; tune constants (retreat horizon/threshold, hysteresis bonus) live.
