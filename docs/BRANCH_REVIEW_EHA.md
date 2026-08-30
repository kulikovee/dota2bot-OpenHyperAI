# Branch Review — `main` → `eha`

Scope: `main` (`cb814c6`) .. `eha` (`97ba219`), 30 commits. Focus is gameplay
strength and behavior-bug risk, not style. The `typescript/` deletion, docs, and
localization/translation churn are excluded as non-behavioral.

Headline: this branch is a **net strength gain**. It adds a genuine 5-man
late-game coordination layer, meaningfully reduces feeding (predictive retreat,
anti-juke, retreat-until-healed), fixes a real creep-threat weighting bug, and
tightens push/siege lane discipline. The main risks are (1) a broad rollout of
the custom attack override to *all* heroes and (2) the coordination layer's
hard "all-5-alive" gate, which can make it switch off at the exact moment it
should matter most.

> **Status note (post-review):** the cheap fixes R6/R7b/R7c/R10/R11 are
> **implemented**, R2 is **partially addressed** (4-man degradation), and two new
> capabilities (Roshan coordination, de-warding) were added. Each affected §2 item
> is tagged with its status below; §6 has the details. Everything implemented is
> **static-verified only** — it still needs the in-game pass + `tools/analyze_desire_log.py`.
> Genuinely still-open: **R1, R3, R4, R5, R7, R8** and the §9 cosmetics.

---

## 1. What's good (makes bots stronger)

### Coordination & teamfighting
- **Shared focus-fire target selection** (`jmz_func.GetBestTeamTarget`, consumed
  by the attack override and `aba_team_coordination.GetFocusTarget`). All bots
  score enemies with the same function and read ally attack targets via the
  Valve API, so they converge on one target without fragile shared state. This
  is the single biggest teamfight upgrade — focused damage wins fights.
- **Kill-commit signal** (`SetKillTarget`/`GetKillTarget`): when an ally stuns/
  roots an enemy below 30% HP, the team commits `DESIRE_ABSOLUTE` to finishing
  it. Correctly bounded with a 3s expiry + alive/valid checks — no staleness.
- **Initiation hold** (`UpdateInitiation` / `ShouldHoldForInitiation`): the
  blink-ready ally nearest the target engages first while others hold a step
  back; fail-open latch releases on commit or timeout. Reduces the classic
  "bots walk in one by one and feed" pattern.
- **Buyback-aware advantage timer**: a push only commits after a ≥2-man lead has
  held for `ADVANTAGE_CONFIRM_SEC`, so instant-respawn / buyback (invisible to
  the bot API) doesn't bait a bad push.
- **Draft-adaptive config** (`ConfigureFromDraft`): deathball lineups push
  harder, scaling/split lineups group later. Cheap, one-time, sensible.

### Not feeding (survivability)
- **Predictive retreat** (`mode_retreat` + `GetIncomingHeroDamage`): bails before
  projected HP after incoming burst drops under a survivable floor (0.25 core /
  0.35 support). This is exactly the right model — reacting to *projected* death,
  not current HP. Big anti-feed win.
- **Anti-juke** (`mode_retreat`, reuses `bot._chaseFatigue`): breaks off a solo
  over-chase (>5s, target still >50% HP, slipped past 900u, no ally near).
  Reduces deaths from tunnel-visioning a fleeing hero into their tower/team.
- **Retreat-until-healed latch** + **<25% force-retreat**: stops the "turn back
  half-dead and immediately die" loop; applied in all phases, not just laning.
- **Dangerous-AoE avoidance** in both retreat and team_roam
  (`IsLocationInDangerousAoe`): step out of Macropyre/Upheaval/shrapnel/etc.

### Objectives & macro
- **Push/siege lane discipline** (`aba_team_coordination`): advance a lane that
  still has towers (mid-first), siege only the exposed rax, mega → end mid.
  Replaces the old "prefer rax-down lane" conflict.
- **Mid-lane bias** in `WhichLaneToPush` (mid/late game) — mid is the win-con lane.
- **Glyph a tier-3 tower at 80%** (other tiers 36%): saves the highground tower,
  which is worth far more than a tier-1/2.
- **Wards bought & placed by all bots** + ward-utility rework: more vision,
  which everything else keys off.
- **Coordinated outpost / disengage / assemble** phases give the team cheap,
  correct group behavior when there's no fight to take.

### Draft, economy & farm macro
- **Role-based 3-2 draft enforcement** (`hero_selection`): slots 1–3 filtered to
  cores, 4–5 to supports (fallback to unfiltered pool). Stops the "5 cores / no
  support" drafts that cripple bot teams. One of the quietly biggest wins here.
- **Expanded weak-hero cap** ("Ed's choice" list): many hard-to-pilot heroes
  (Invoker, Storm, TA, Muerta, Slark, Weaver, …) are now weight-capped so bots
  pick heroes they actually play well. Costs draft diversity, worth it for strength.
- **Neutral camp stacking** (`aba_site.GetStackDesire/GetStackableCamp` + farm
  mode): a free pos 4/5 peels at the minute mark to stack an own-jungle camp.
  More jungle gold for cores — a real macro upgrade bots normally lack.
- **Late-game farm suppression** (`mode_farm`, cap 0.03 when `IsLateGame`): forces
  the team to group/defend/push instead of split-farming a won/losing game.
- **All-bot warding, decoupled from position** (`item_purchase`): any bot under
  25k net worth tops up obs/sentry stock. More vision overall.
- **Shop/objective discipline**: bots won't peel to side/secret shop or Tormentor
  while pushing highground or once cores are fat (`IsTeamPushingSecondTierOrHighGround`).
- **Liberal lane sustain**: healing-item buy threshold widened (level <12, HP <0.85)
  so bots don't sit in lane bleeding.

### Item usage & buyback
- **Emergency defensive buyback** (`BuybackUsageComplement`): mid/late game, enemies
  within 3000 of our ancient, ≤2 allies alive, respawn >45s → buy back to defend
  the base. This is exactly when buyback wins games; a strong, correct addition.
- **Pre-emptive BKB** (`ShouldPreActivateBKB` in the BKB consider): pop BKB *before*
  eating a chain-disable rather than after. Directly seeds the "reactive defensive
  itemization" feature below.
- **HP-scaled sustain triggers** (tango, armlet): heal thresholds now scale with max
  HP (~15% loss / ~85% HP) instead of a flat 200-HP loss, so low-HP-pool supports
  actually top up in lane instead of bleeding to 40%.
- **Smoke of Deceit wired into `TEAM_ROAM`**: bots now consider Smoke during the
  coordinated roam/gank phase (and a vestigial pre-horn smoke use was removed).
  Partial seed for coordinated smoke ganks.

### Correctness fixes
- **`({string.find(...)}) ~= nil` bug fixed** in `aba_defend`. The table-wrap made
  every one of those branches *always* truthy, so creep threat weighting always
  took the first match regardless of unit name. This silently corrupted defend
  desire; the fix is real and complete (no instances remain in `bots/`).
- **Attacking-ward fix** (`attacking_wards.lua`): use the ward's own attack range
  (not the inflated hero range) and sustained attack (`bOnce = false`). Serpent/
  plague/death wards now actually hit towers and keep hitting.
- **Ward-spot unreachable-abandon** (`mode_ward`): a debounced "stopped getting
  closer → mark spot unreachable, back off" fixes bots stalling forever trying to
  path to an unpathable cliff ward spot. The whole ward utility also shrank from
  ~660 lines to 5 focused helpers — simpler and more robust.
- **Turbo-time standardization** (`GetTurboAdjustedTime`): unifies scattered
  `*1.65` / `*2` turbo multipliers so time-based gates agree across modules
  (including ~20 farm-timing sites in `aba_site`).
- **Target-scoring nuance** (`ScoreEnemyTarget`): tower-hug deprioritization,
  blade-mail penalty, "hitting me" bonus, killability × hero-priority. Good model.
- **Dispenser- & courier-aware ward counting** (`Item.GetWardCharges`): counts
  charges inside a combined `item_ward_dispenser` (primary=obs, secondary=sentry)
  *and* wards in transit on the courier. Plain `GetItemCharges` missed both, which
  caused over-buying — this is the correct fix for that miscount.
- **Minion building-target fix** (`minion_lib/utils.GetWeakest`):
  `GetActualIncomingDamage` returns 0 for buildings → `killUnitTime` = infinity →
  buildings were silently dropped as targets. Clamped to 1 so summons can pick
  towers/rax/ancient. Complements the attacking-ward fix.
- **`FindAllyWithName` string.find bug fixed** (`utils`): same table-wrap
  always-truthy defect — it returned the *first* ally regardless of the name
  queried. Currently has no callers, so this is a latent fix (no live impact yet).

---

## 2. What's bad or potentially bad (weaker / behavior-bug risk)

### R1 — Focus-fire override now runs for ALL heroes (highest risk)
`mode_attack_generic.lua` sets `USE_FOCUS_FIRE_ATTACK = true`, so every hero now
routes through `override_generic/mode_attack_generic` instead of Valve's default
attack for non-"buggy" heroes. That override's desire logic (e.g. the new
`botHP >= 0.55` laning gate, kill-commit block, tower-dive checks) was originally
tuned for a small set of broken heroes and now governs the entire roster.
- Risk: heroes that behaved fine on Valve's default may regress in lane trading,
  harass timing, or all-in commitment.
- Recommendation: treat as an experiment behind the flag it already has. Test a
  broad hero sample (melee cores, ranged supports, high-mobility) and keep a
  per-hero opt-out list rather than a single global boolean.

### R2 — Coordination hard-gates on all-5-alive (design smell) · ⚠️ PARTIALLY FIXED (§6)
**Status:** `MIN_COORD_ALLIES = 4` now lets coordination run 4-man (defend / disengage /
press a *confirmed* lead only; never initiates an even fight short-handed). The full
continuous-confidence version + "keep the shared focus target through a fight" (§3.2)
are still open. Original analysis below.

`GetPlan` returned `IDLE` whenever `allyAlive < 5`. In real late-game fights
someone is almost always dead, so PUSH/SIEGE/GANK/DISENGAGE coordination tends to
**switch off precisely when a fight breaks out**, handing control back to
each bot's individual logic mid-engagement. This can cause:
- Jarring transitions (team coordinates a push → one death → everyone scatters).
- The coordinated disengage never firing during the fight that actually needs it.
- The whole layer being active mostly during the calm *before* a fight, not during.
- Recommendation: degrade gracefully. Allow 4-man (and maybe 3-man) coordination
  with scaled aggression, and keep the shared focus target alive through a fight
  even if a teammate dies. The FIGHT phase already stands down for 2+ enemies
  near; the all-5 gate is the blunter, more damaging cutoff.

### R3 — Coordination only exists after 20 min
`GATE_TIME = 20*60` (turbo-adjusted). All of the coordination value is late-game
only; early/mid grouping still relies on the older per-lane push logic. That's a
defensible scoping choice, but it means "5-man tempo" — often strongest at
15–25 min power spikes — is left on the table for the first 20 minutes.

### R4 — Tanky summons are now hard-ignored (`DESIRE_NONE`)
`aba_special_units`: warlock golem, lone druid bear, brewmaster brewlings, and
tombstone all return `BOT_ACTION_DESIRE_NONE`. Usually correct (no kill reward,
tanky), but a golem/bear diving a low-HP bot will now be *completely ignored*
while it chunks the bot — the bot won't peel or kill it even when it's lethal and
killable. Consider a conditional: engage if it's low enough to kill quickly AND
it's the thing currently killing me.

### R5 — Latent nil-index on `GetNearbyTowers` override
`aba_global_overrides` returns `nil` from `GetNearbyTowers` when
`not self:CanBeSeen()`. Several call sites (including the new kill-commit block in
the attack override) index `[1]` / take `#` without a nil guard. Safe today (a
bot's own hero is always visible to its own team), but brittle if that helper is
ever queried on a non-hero or fogged unit. Add a `nil`-guard at the risky call
sites, or have the override return `{}` instead of `nil`.

### R6 — Late-game farm cap fights the split-push plan · ✅ FIXED (§6)
**Status:** split-push carries (`TeamCoord.IsSplitPusher`) are now exempt from the cap.

`mode_farm` caps farm desire at 0.03 once `IsLateGame`, but the coordination
layer explicitly recognizes `SPLIT_HEROES` (AM, Medusa, TB, Naga, …) that *should*
keep farming/split-pushing late. A late-game Anti-Mage is now forced to group
instead of doing the thing that wins with that hero. Recommend exempting
designated split-pushers (or gating the cap on team net-worth deficit, not just clock).

### R7 — All-bot ward buying can tax core economy
Ward top-up is gated only on `botWorth < 25000`, so **cores** under 25k also spend
gold on wards. The over-buy *miscount* is now fixed (dispenser/courier-aware
counting), so the remaining issue is purely economic: cores shouldn't be spending
item gold on routine wards. Recommend restricting routine ward purchases to
supports (or the two lowest-net-worth living allies).

### R7b — Start-rune assignment is now random per bot (collisions) · ✅ FIXED (§6)
**Status:** rune is now assigned distinctly by position, so each has one owner.

`mode_rune` replaced deterministic per-lane/position rune targets with each bot
independently picking one of four runes (`RandomInt(1, #nRuneList)`, 2 bounty + 2
power). With 5 bots and 4 runes, collisions are guaranteed, and independent random
means a valuable **power rune can go entirely ungrabbed** while two bots contest
the same bounty. The old logic distributed by lane/pos to avoid exactly this.
Recommend a distinct assignment (e.g. by player-id index into the rune list) so
each rune has one owner.

### R7c — `HasEnemyKeyAbilityOnCooldown` is a near-constant "true" · ✅ FIXED (§6)
**Status:** now requires ≥ half the alive enemies to have a key ability down.

It returned true if *any single* enemy important ability had >3s cooldown — across a
5-hero team that's almost always the case, so the `+0.2` push bonus (with allies≥3)
fires nearly continuously rather than signalling a real "their key spells are down"
window. Tighten to require the enemy *initiator's* key ability down, or N abilities
down at once, or it's just a flat push buff wearing a situational costume.

### R8 — Focus-fire convergence is softer than advertised
`GetBestTeamTarget`'s comment says all bots "converge on the same target," but the
score includes per-bot terms (distance, `WasRecentlyDamagedByHero`, chase-fatigue),
so convergence is *emergent* — carried mostly by the `+12 per ally attacking`
bonus, not guaranteed. Fine in practice, but don't rely on tight 5-man focus
outside the hard `GANK` focus target. If tighter focus is wanted, raise the
ally-attacking weight or seed all bots from one shared "primary target."

### R10 — Desire arbitration: DISENGAGE is too weak to override attack · ✅ FIXED (§6)
**Status:** `DISENGAGE_DESIRE` raised 0.80 → 0.92 (clears the attack band; a locked
ABSOLUTE kill-commit still wins). The systematic desire-band contract (§3.7) is still open.

This is an *emergent* issue no single-file review catches. Every new system injects
a competing mode desire and the engine picks the max each frame. Using Valve's
standard scale (NONE 0, LOW .25, MODERATE .35, HIGH .7, VERYHIGH .9, ABSOLUTE 1.0),
the injected floors are:

| Source | Phase / condition | Floor |
|---|---|---|
| Coordinator SIEGE | rax exposed | 0.95 |
| Coordinator DEFEND | threatened lane | 0.90 |
| Coordinator PUSH | man-advantage | 0.85–0.95 |
| Coordinator GANK (team_roam) | HP-ramped | ≤0.90 |
| Coordinator **DISENGAGE** (retreat) | bloodied, no lead | **0.80** |
| Retreat <25% HP | any | 0.95 |
| Retreat predictive | about to die | 0.70→1.00 |
| Retreat until-healed | <75% after retreat | 0.80 |
| Retreat anti-juke | over-chase | 0.70 |
| Attack (EMA-smoothed) | kill/teamfight | →1.00 (lagged) |
| Attack | laning | →0.90 (lagged) |

The problem: **DISENGAGE only lifts retreat to 0.80, but a bot actively attacking
sits near VERYHIGH (0.90).** So the coordinator says "everyone pull out before we
feed," but the deepest, most-committed bots — exactly the ones about to die —
keep attacking and ignore it. DISENGAGE is half a brake. Fix: have DISENGAGE also
suppress attack desire, or raise its floor above the attack band (≥0.92). The
same holds for anti-juke (0.70) losing to an in-progress attack (0.90).

### R11 — Attack desire is EMA-smoothed, so kill-commit lags · ✅ FIXED (§6)
**Status:** `GetActualDesire` now snaps up instantly and smooths only the decay.

`GetActualDesire` returned `0.7*previous + 0.3*target`, so attack desire ramped
instead of snapping. Good for anti-oscillation, but it means the ABSOLUTE
kill-commit (R-good item) takes several frames to actually reach a winning value,
and a competing 0.7–0.8 desire can transiently outrank it — the bot hesitates on
the finish it was told to commit to. Consider exempting the kill-commit / retreat
transitions from the EMA (snap up instantly, smooth only the decay).

Note (design is sound here): the shared-blackboard assumption in
`aba_team_coordination` — module-level `state` shared across all 5 bots — is
**correct** and consistent with how `global_cache` already works (one team Lua
state; `require`d modules are singletons; only `GetBot()`/`bot.*` fields are
per-bot). No bug there; worth affirming since the whole design rests on it.

### R9 — Minor
- Mode hysteresis is now on `farm`, `roam`, and `team_roam` (good), but still not on
  `attack`/`push`/`defend`/`retreat`, which can still oscillate. Consider finishing
  the rollout for consistency.
- **Chase-fatigue sawtooth**: `_chaseFatigue[id].startTime` is cleaned up 10s after
  it's *created*, then recreated fresh — so the chase penalty and the retreat
  anti-juke (which fires at >5s) reset every ~10s, briefly letting a bot resume an
  over-chase. Track "last progress time" instead of a hard 10s TTL if this matters.
- **Neutral stacking is timing-simplified**: it drags creeps 450u toward the ancient
  rather than computing the camp box, so some camps may not actually stack. Low
  downside (a few wasted support-seconds), but verify it stacks in-game before
  trusting it as farm income.
- **Pick schedule is now simultaneous** (`step = GetTeam() * 0`, jitter removed): all
  slots pick at the same instant. Relies on the scorer/ban logic to avoid collisions;
  works, but the staggering that made picks robust to races is gone.
- `ChoosePushLane` top/bot branches are effectively dead: any downed T3 routes to
  SIEGE first, so the PUSH branch only ever sees "all T3 up" → returns mid. Harmless
  but misleading; simplify.
- Turbo defend gate changed `*1.65 → *2`, so defend/laning time-gates trigger a
  bit earlier in Turbo. Intentional-looking, just note it.
- `OutpostAvailable` builds its unit list once at module load and never rebuilds;
  fine because outposts are static, but relies on that invariant.

---

## 3. What could be improved / reworked

1. **Graceful coordination degradation** (addresses R2/R3) — the single highest-
   value rework. Replace the binary all-5/20-min gate with a continuous
   "coordination confidence" driven by alive count, net-worth lead, and objective
   timers, so the team groups when it's *correct* to, not only in a narrow window.
2. **Keep the shared focus target through a fight** even as members die, so focus
   fire doesn't evaporate the instant coordination drops.
3. **Attack-override rollout hardening** (R1) — per-hero opt-in/out, and a small
   A/B harness (win-rate or a proxy like average deaths/net-worth) before making
   it the default for everyone.
4. **Reconcile farm vs split-push** (R6) — ✅ the split-push exemption is done; the
   remaining half is **moving routine warding off cores** (R7, still open), so the
   economy plan and the coordination plan stop contradicting each other.
5. **Consolidate the two "creep threat weight" tables** in `aba_defend`
   (`WeightedEnemiesAroundLocation` and `ShouldDefend`) — they duplicate the same
   name→weight logic and drifted once already (that was the source of the
   `string.find` bug). One shared helper prevents the next divergence.
6. **Vision-gated aggression** — much of the push/gank logic commits on positional
   heuristics without confirming the enemy is actually *seen*. Tie commitment to
   real vision (wards, recent-seen) to avoid walking into fog.
7. **A coherent desire-band contract** (addresses R10/R11) — the floors were each
   chosen locally and now collide (DISENGAGE 0.80 < attack 0.90). Define one
   explicit ordering — e.g. survival (retreat) > coordinator-emergency (defend/
   disengage) > coordinator-objective (push/siege/gank) > individual attack/farm —
   and set every floor from that table so a mode can't silently outrank the thing
   that's supposed to override it. Cheap once, prevents a whole class of "why won't
   the bot pull out" bugs.

---

## 4. Recommended next features (ordered by strength-per-effort)

1. **Roshan coordination** — *first pass implemented* (see §6). The team now groups
   for Rosh in a safe window. Next extension: leverage the resulting **aegis** into
   an immediate coordinated highground push (tie the post-Rosh state into the PUSH
   phase), and add smoke/vision setup before committing to the pit.
2. **Post-fight tempo objectives.** After an ace / multi-kill, automatically
   convert the advantage into Rosh or rax instead of drifting back to farm.
   Directly closes out won games — bots' classic weakness.
3. **Own-team buyback / highground patience.** Don't throw into highground
   without a creep wave and without buyback/number advantage. Prevents the
   most common bot throw (feeding highground repeatedly).
4. **Reactive defensive itemization.** Pre-emptive BKB use already exists
   (`ShouldPreActivateBKB`); extend it to *buying/holding* decisions — pick up BKB,
   Force Staff, Glimmer, Lotus, etc. in response to the enemy lineup's key spells.
   Big survivability lever, and half the plumbing is already there.
5. **Smoke ganks (finish the seed).** Smoke *usage* is already wired into
   `TEAM_ROAM`; what's missing is *buying* smoke and having the coordinator time the
   initiation around it (approach under smoke → break on the shared focus target).
   The GANK phase + focus target already exist, so this is mostly glue.
6. **Mid-game 4-1 split-push.** While 4 group, assign one split-pusher (the
   `SPLIT_HEROES` set already exists) to pressure a side lane with TP-defense
   discipline. Creates map pressure instead of 5-man deathballing everything.
7. **Neutral-item / shard / aghs usage awareness.** Ensure timing-power items and
   upgrades are bought and actively used; easy strength that's often neglected.
8. **Threat-map retreat/positioning** — extend `IsLocationInDangerousAoe` into a
   lightweight danger field so bots path *around* threat, not just flee once inside.
9. **De-warding** — *first pass implemented* (see §6). A revealed enemy observer
   ward now gets killed by a nearby, safe bot. Next extension: have a sentry-carrying
   bot proactively *place* a sentry at a suspected enemy spot to reveal-then-kill,
   rather than only finishing wards our defensive sentries happen to reveal.

---

## 5. Bottom line

Ship it after an in-game pass, but prioritize testing two things: the
all-heroes focus-fire override (R1) and how the coordination layer behaves the
moment the first hero dies in a fight (R2). Those are where a "makes bots
stronger" change is most likely to hide a regression. Everything else is
solidly positive, and the anti-feed retreat work plus the 3-2 draft enforcement
alone should visibly raise the bots' floor.

One internal tension remains (the farm-cap-vs-split-push half, R6, is fixed): **cores
spending gold on routine wards** (R7). Cheap fix with clear upside — restrict routine
ward purchases to the two lowest-net-worth living allies.

The most impactful *next* investment is turning teamfight wins into objectives
(Roshan + post-fight rax), which is the bots' biggest current gap.

---

## 6. Fixes applied in this review pass

Five of the cheap, high-confidence items above were implemented directly (static
only — no Lua runtime, so they still need the in-game pass):

- **R10** — `X.DISENGAGE_DESIRE` 0.8 → **0.92** so DISENGAGE clears the attack
  VERYHIGH band and committed bots actually pull out (a locked ABSOLUTE kill-commit
  still wins). *Tuning watch:* if bots over-disengage from winning fights, dial to 0.90–0.91.
- **R11** — attack desire (`GetActualDesire`) now **snaps up, smooths only the
  decay**, so kill-commits/engages aren't lagged into losing to a competing mode.
- **R6** — added `TeamCoord.IsSplitPusher(bot)`; the late-game 0.03 farm cap now
  **exempts split-push carries** (their normal cap still loses to defend/push/retreat).
- **R7b** — start-rune assignment is now **distinct by position** instead of an
  independent random roll, so no rune is left ungrabbed.
- **R7c** — `HasEnemyKeyAbilityOnCooldown` now requires **≥ half the alive enemies**
  to have a key ability down, turning a near-permanent push buff into a real window.

**Roshan coordination (new, `aba_team_coordination.lua` + `mode_roshan_generic.lua`)**
— a parallel `TeamCoord.ShouldRoshan()` signal (deliberately *not* a GetPlan phase, to
leave the tested FSM untouched) fires only in a safe window: past a 15-min gate, Rosh
up, ≥ `MIN_COORD_ALLIES` alive, at least hero parity, and not already committed to a
push/defend/fight. `mode_roshan` applies it as a **0.8 desire floor after all its own
safety gates** (DPS, inventory space, enemies near the pit, base safety), so it never
forces an unsafe Rosh — it just pulls farmers/pushers to the pit so the team takes it
together instead of trickling in. The desire logger will show `mode=ROSHAN` converging.

**De-warding (new capability, `mode_ward_generic.lua`)** — bots now destroy revealed
enemy observer wards. `GetKillableEnemyWard` scans `UNIT_LIST_ENEMY_WARDS` for an
alive, visible, unguarded (no enemy hero within 1200) observer ward in range; ward
mode then returns a **LOW**, HP-scaled desire and Think walks over and attacks it
(re-validating first). Inherits every `IsSuitableToWard` safety gate (won't fire
while retreating/defending/targeted/recently-damaged), so it's purely opportunistic —
it closes the loop on wards our own sentries reveal but previously left standing.

**R2 (partial, conservative)** — coordination no longer collapses to `IDLE` the
instant one hero dies. `MIN_COORD_ALLIES = 4` lets it run 4-man, but under a strict
invariant: a short-handed team only **defends, disengages, or presses an
already-confirmed 2-man lead** — it never *initiates* an even fight (the
opportunistic GANK/ASSEMBLE/OUTPOST hunt still requires all 5). One-line revert
(set back to 5) if the logger shows 4-man over-commitment. The full continuous-
confidence version of R2 is still future work.

Still open (deliberately — not "cheap"): **R1** (all-heroes focus-fire rollout —
needs testing/opt-out, not a code tweak) and the R9 cosmetic items.

### Instrumentation added (`FunLib/debug_desire_log.lua`)

A read-only logger, hooked once into `AbilityUsageThink`, prints each bot's winning
mode + desire, HP, attack target, and the shared coordination phase once per second
(to `console.<matchid>.log`). It changes no behavior and is toggled by `ENABLED` in
that file (currently ON). Use the next lobby run to answer the open questions with
data instead of inference:
- **R10:** during a coordinator `DISENGAGE`, do bloodied bots actually flip to
  `RETREAT`, or do they stay `ATTACK`? (Grep `coord=DISENGAGE` and check the `mode=`.)
- **R2:** watch `coord=` the moment a hero dies — does it fall to `IDLE`?
- **R1/R8:** do the five `atk=` targets converge on one hero in a fight?
- **R11:** does `mode=ATTACK des=` jump promptly on a kill-commit or ramp slowly?

Turn `ENABLED` off once a representative run is captured.

**Analyzer:** `tools/analyze_desire_log.py` parses the log and answers the questions
automatically (per team), so you don't eyeball thousands of lines:

```
python3 tools/analyze_desire_log.py console.<matchid>.log
```

It reports, with a pass/check verdict each: R10 (during `coord=DISENGAGE`, the
RETREAT-vs-ATTACK mode mix), R2 (how often `coord` drops to `IDLE` right after a
death), R1/R8 (average attack-target concentration in multi-bot fights), and Roshan
(how many bots group into `mode=ROSHAN` together). Each log line now also carries
`team=` so the two teams' coordination is analyzed separately.

**Suggested workflow:** run one lobby to ~30+ min → grab `console.<matchid>.log` →
run the analyzer → let the verdicts prioritize the next change (raise the R10 floor?
revert `MIN_COORD_ALLIES` to 5? tighten focus-fire? confirm Rosh grouping fires).

---

## Appendix — coverage

Reviewed in depth: `aba_team_coordination` (new, full), its 6 consumers
(`aba_push`, `aba_defend`, `mode_team_roam`, `mode_outpost`, `mode_retreat`,
attack override), the shared primitives (`GetBestTeamTarget`/`ScoreEnemyTarget`,
`GetIncomingHeroDamage`, `ApplyModeHysteresis`, `GetTurboAdjustedTime`,
`GetKillTarget`/`SetKillTarget`), `aba_special_units`, `attacking_wards`,
`mode_farm` (stacking + late-game cap), `hero_selection` (3-2 + weak cap + pick
schedule), `item_purchase` (warding + healing), `aba_site` (stacking + turbo
timings), `aba_item` (dispenser/courier ward counting), `utils`
(`HasEnemyKeyAbilityOnCooldown`, `FindAllyWithName` fix), `minion_lib/utils`
(building-target fix), `mode_rune` (rune assignment + pickup gate), the ward
rework shape (`aba_ward_utility`/`mode_ward`), and the shop/laning discipline
changes. All new cross-module references were verified to resolve against real
definitions; no missing functions or circular requires. Static analysis only —
no Lua runtime was available, so tuning-sensitive claims need the in-game pass.

Not deep-read (low behavioral risk / mostly translations & tuning constants):
the bulk of `ability_item_usage_generic.lua` beyond the glyph/armlet/BKB hunks,
and the localization/`aba_team_names` churn.
