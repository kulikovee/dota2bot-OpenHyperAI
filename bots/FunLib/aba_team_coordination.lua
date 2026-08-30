-- Shared 5-man coordination blackboard.
-- All bots on a team run in one Lua VM, so this module-level `state` is genuinely
-- shared: every bot reads the same plan. Late game the team ganks the most
-- important enemy hero at full strength, presses a man-advantage by pushing one
-- lane together (preferably mid), and pulls back to regroup when outnumbered.

local J = require(GetScriptDirectory()..'/FunLib/jmz_func')
local GlobalCache = require(GetScriptDirectory()..'/FunLib/global_cache')

local X = {}

local bDebugMode = ( 1 == 10 )  -- flip to (1 == 1) to log phase transitions

local GATE_TIME       = 20 * 60   -- turbo-adjusted seconds before coordination engages
local ROSHAN_GATE_TIME = 15 * 60  -- turbo-adjusted seconds before a team Rosh call is worth it
local MIN_COORD_ALLIES = 4        -- coordinate down to 4 alive (was a hard 5); a short-
                                  -- handed team only defends / disengages / presses a
                                  -- CONFIRMED lead -- it never initiates an even fight.
                                  -- Set back to 5 to restore the old all-or-nothing gate.
local PLAN_TTL        = 0.2       -- shared recompute cadence
local FOCUS_RANGE     = 2500      -- an ally must be this close to a candidate to focus it
local MIN_GANK_SCORE  = 0         -- don't commit the team to a target scoring below this
local PREFERRED_LANE  = LANE_MID  -- push the middle by default; central and quickest to rax
local DEFEND_THREAT   = 0.8       -- native defend-lane desire that counts as a base emergency

-- A push is only worth it on a real, lasting man-advantage.
local ADVANTAGE_MIN_DOWN    = 2   -- enemies that must be dead before we commit to a push
local ADVANTAGE_CONFIRM_SEC = 2.0 -- ...and stay dead this long, so a buyback / instant respawn
                                  --    (both hidden from the bot API) pops the count back up first
local ENGAGE_RADIUS         = 1600 -- while pushing, enemies this close stop the push (gank/fight)

-- Initiation ownership (conservative, fail-open, single toggle).
local ENABLE_INITIATION_HOLD = true
local INIT_RANGE        = 1400    -- initiator must be this close to the target to prime a hold
local INIT_ENGAGE_DIST  = 700     -- initiator this close to target = committed, release the hold
local INIT_HOLD_SECONDS = 2.5     -- hard cap: hold never lasts longer than this

-- Advantage sizing: bigger man-advantage -> push harder / deeper.
-- GATE_TIME and PUSH_BOOST_BASE are defaults; ConfigureFromDraft() may shift them
-- once at the start of the game based on the team's lineup.
local PUSH_BOOST_BASE = 0.85
local PUSH_BOOST_STEP = 0.05
local PUSH_BOOST_MAX  = 0.95

-- Lineups that want to group and end the game early (siege / deathball / big ults).
local PUSHER_HEROES = {
    npc_dota_hero_death_prophet = true, npc_dota_hero_leshrac = true,
    npc_dota_hero_pugna = true, npc_dota_hero_lycan = true,
    npc_dota_hero_beastmaster = true, npc_dota_hero_furion = true,
    npc_dota_hero_broodmother = true, npc_dota_hero_shadow_shaman = true,
    npc_dota_hero_lich = true, npc_dota_hero_venomancer = true,
    npc_dota_hero_dragon_knight = true, npc_dota_hero_luna = true,
    npc_dota_hero_enchantress = true, npc_dota_hero_undying = true,
    npc_dota_hero_tidehunter = true, npc_dota_hero_magnataur = true,
    npc_dota_hero_enigma = true, npc_dota_hero_dark_seer = true,
}

-- Scaling carries / split-pushers that want farm and to group late.
local SPLIT_HEROES = {
    npc_dota_hero_spectre = true, npc_dota_hero_medusa = true,
    npc_dota_hero_antimage = true, npc_dota_hero_terrorblade = true,
    npc_dota_hero_naga_siren = true, npc_dota_hero_phantom_lancer = true,
    npc_dota_hero_morphling = true, npc_dota_hero_faceless_void = true,
    npc_dota_hero_lone_druid = true, npc_dota_hero_weaver = true,
}

X.DEFEND_BOOST        = 0.9       -- defend-lane floor while collapsing as a team

local DISENGAGE_HP    = 0.35      -- avg ally HP this low with no lead -> pull out together
local ASSEMBLE_SPREAD = 3500      -- an ally this far from the group -> regroup before engaging
local SIEGE_BOOST     = 0.95      -- max push commitment once a rax is exposed
X.DISENGAGE_DESIRE    = 0.92      -- retreat floor while disengaging; must clear the
                                  -- attack VERYHIGH (0.9) band or committed bots ignore it
                                  -- (a locked ABSOLUTE kill-commit still wins, by design)
X.OUTPOST_BOOST       = 0.9       -- outpost desire floor while grabbing one as a team

local state = {
    phase     = 'IDLE',           -- IDLE|GANK|PUSH|SIEGE|DEFEND|ASSEMBLE|OUTPOST|DISENGAGE|FIGHT
                                  -- (FIGHT drives no hooks: coordinator stands down for a teamfight)
    target    = nil,              -- enemy hero to focus during GANK
    lane      = nil,              -- lane to push (PUSH/SIEGE) or defend (DEFEND)
    pushBoost = PUSH_BOOST_BASE,  -- desire floor for the push lane
    initiator = nil,              -- ally designated to engage first during GANK
    assemble  = nil,              -- staging point to regroup at during ASSEMBLE
}
local lastPlanTime = -1
local advantageSince = nil  -- when the current 2-man advantage began (buyback confirm timer)

-- Per-engagement initiation bookkeeping. `released` latches once the initiator
-- commits (or times out) so the team never re-holds on the same target.
local init = { target = nil, initiator = nil, holdStart = nil, released = false }

local function ClosestAllyToLoc(loc)
    local best, bestDist
    for i in pairs(GetTeamPlayers(GetTeam())) do
        local m = GetTeamMember(i)
        if J.IsValidHero(m) and m:IsAlive() and not J.IsSuspiciousIllusion(m) then
            local d = GetUnitToLocationDistance(m, loc)
            if bestDist == nil or d < bestDist then
                best, bestDist = m, d
            end
        end
    end
    return best, bestDist
end

-- Opportunistic best kill: score each enemy from the ally nearest to it, so the
-- distance term in J.ScoreEnemyTarget stays meaningful, and take the global max.
-- Returns nil when nothing scores above MIN_GANK_SCORE, so the team doesn't chase
-- an out-of-reach target.
local function PickFocusTarget()
    local best, bestScore = nil, J.SCORE_INVALID_TARGET
    for _, enemy in pairs(GetUnitList(UNIT_LIST_ENEMY_HEROES)) do
        if J.IsValidHero(enemy) and J.CanBeAttacked(enemy) then
            local anchor, dist = ClosestAllyToLoc(enemy:GetLocation())
            if anchor ~= nil and dist <= FOCUS_RANGE then
                local score = J.ScoreEnemyTarget(anchor, enemy, nil)
                if score > bestScore then
                    best, bestScore = enemy, score
                end
            end
        end
    end
    if bestScore < MIN_GANK_SCORE then return nil end
    return best
end

-- Regular push: advance a lane that still has towers to take (progress), mid
-- first. Don't waste a push on an already-done lane -- that's SIEGE territory.
local function ChoosePushLane()
    local e = GetOpposingTeam()
    if not J.IsT3TowerDown(e, LANE_MID) then return LANE_MID end
    if not J.IsT3TowerDown(e, LANE_TOP) then return LANE_TOP end
    if not J.IsT3TowerDown(e, LANE_BOT) then return LANE_BOT end
    return PREFERRED_LANE  -- all tier-3 down: nothing left to advance, go mid
end

-- Siege: commit where a rax is already exposed; mega (all rax down) -> mid.
local function ChooseSiegeLane()
    local e = GetOpposingTeam()
    if J.IsT3TowerDown(e, LANE_MID) then return LANE_MID end
    if J.IsT3TowerDown(e, LANE_TOP) then return LANE_TOP end
    if J.IsT3TowerDown(e, LANE_BOT) then return LANE_BOT end
    return PREFERRED_LANE
end

local function AnyRaxExposed()
    local e = GetOpposingTeam()
    return J.IsT3TowerDown(e, LANE_TOP) or J.IsT3TowerDown(e, LANE_MID) or J.IsT3TowerDown(e, LANE_BOT)
end

-- All enemy barracks dead -> we have mega-creeps, end it (mid).
local function AllEnemyRaxDown()
    return not J.Utils.IsAnyBarracksOnLaneAlive(true, LANE_TOP)
       and not J.Utils.IsAnyBarracksOnLaneAlive(true, LANE_MID)
       and not J.Utils.IsAnyBarracksOnLaneAlive(true, LANE_BOT)
end

-- Any of OUR barracks down -> enemy is mega-pushing us; treat as an emergency.
local function OurRaxDown()
    return not J.Utils.IsAnyBarracksOnLaneAlive(false, LANE_TOP)
        or not J.Utils.IsAnyBarracksOnLaneAlive(false, LANE_MID)
        or not J.Utils.IsAnyBarracksOnLaneAlive(false, LANE_BOT)
end

local function PushBoostFor(allyAlive, enemyAlive)
    local advantage = allyAlive - enemyAlive
    local boost = PUSH_BOOST_BASE + math.max(advantage - 1, 0) * PUSH_BOOST_STEP
    return math.min(boost, PUSH_BOOST_MAX)
end

-- Average HP over alive allies (1 = all full). Cheap read of team fight-state.
local function AvgAllyHP()
    local sum, n = 0, 0
    for i in pairs(GetTeamPlayers(GetTeam())) do
        local m = GetTeamMember(i)
        if J.IsValidHero(m) and m:IsAlive() and not J.IsSuspiciousIllusion(m) then
            sum, n = sum + J.GetHP(m), n + 1
        end
    end
    if n == 0 then return 1 end
    return sum / n
end

-- Group centroid and the farthest ally's distance from it (a spread metric).
local function TeamCentroidAndSpread()
    local sx, sy, members = 0, 0, {}
    for i in pairs(GetTeamPlayers(GetTeam())) do
        local m = GetTeamMember(i)
        if J.IsValidHero(m) and m:IsAlive() and not J.IsSuspiciousIllusion(m) then
            local loc = m:GetLocation()
            sx, sy = sx + loc.x, sy + loc.y
            members[#members + 1] = m
        end
    end
    if #members == 0 then return nil, 0 end
    local c = Vector(sx / #members, sy / #members)
    local spread = 0
    for _, m in ipairs(members) do
        local d = GetUnitToLocationDistance(m, c)
        if d > spread then spread = d end
    end
    return c, spread
end

-- Catchable enemy heroes within ENGAGE_RADIUS of the group centroid.
local function EnemiesNearTeam()
    local centroid = TeamCentroidAndSpread()
    local near = {}
    if centroid == nil then return near end
    for _, e in pairs(GetUnitList(UNIT_LIST_ENEMY_HEROES)) do
        if J.IsValidHero(e) and J.CanBeAttacked(e)
        and GetUnitToLocationDistance(e, centroid) <= ENGAGE_RADIUS then
            near[#near + 1] = e
        end
    end
    return near
end

-- Is there an enemy/neutral outpost we can capture? (mode_outpost handles the
-- suitability details; this only gates the coordinator phase.)
local outpostUnits = nil
local function OutpostAvailable()
    if outpostUnits == nil then
        outpostUnits = {}
        for _, u in pairs(GetUnitList(UNIT_LIST_ALL)) do
            local n = u:GetUnitName()
            if n == '#DOTA_OutpostName_North' or n == '#DOTA_OutpostName_South' then
                outpostUnits[#outpostUnits + 1] = u
            end
        end
    end
    for _, op in ipairs(outpostUnits) do
        if not op:IsNull() and not op:IsInvulnerable() and op:GetTeam() ~= GetTeam() then
            return true
        end
    end
    return false
end

-- Designate a blink-ready ally nearest the target as the initiator. Sets
-- state.initiator while the others should hold; latches `released` (fail-open)
-- as soon as the initiator commits, no initiator exists, or the hold times out.
local function UpdateInitiation(target, now)
    state.initiator = nil
    if not ENABLE_INITIATION_HOLD or not J.IsValidHero(target) then
        init.target = nil
        return
    end

    if target ~= init.target then          -- new focus: fresh engagement
        init.target, init.initiator, init.holdStart, init.released = target, nil, nil, false
    end
    if init.released then return end

    local best, bestDist
    for i in pairs(GetTeamPlayers(GetTeam())) do
        local m = GetTeamMember(i)
        if J.IsValidHero(m) and m:IsAlive() and not J.IsSuspiciousIllusion(m)
        and J.CanBlinkDagger(m) then
            local d = GetUnitToUnitDistance(m, target)
            if d <= INIT_RANGE and (bestDist == nil or d < bestDist) then
                best, bestDist = m, d
            end
        end
    end

    if best == nil then                    -- nothing to wait for: engage now
        init.released = true
        return
    end
    if init.initiator ~= best then
        init.initiator, init.holdStart = best, now
    end
    if bestDist <= INIT_ENGAGE_DIST or (now - init.holdStart) > INIT_HOLD_SECONDS then
        init.released = true               -- committed or timed out
    else
        state.initiator = best
    end
end

-- Runs once, after all 5 allies have spawned. A deathball lineup groups earlier
-- and pushes harder; a scaling / split-push lineup groups later.
local draftConfigured = false
local function ConfigureFromDraft()
    if draftConfigured then return end
    local allies = GetUnitList(UNIT_LIST_ALLIED_HEROES)
    if #allies < 5 then return end
    draftConfigured = true

    local pushers, splitters = 0, 0
    for _, h in pairs(allies) do
        local n = h:GetUnitName()
        if PUSHER_HEROES[n] then pushers = pushers + 1 end
        if SPLIT_HEROES[n]  then splitters = splitters + 1 end
    end

    -- Never engage before 20 min (hard rule), so a deathball only pushes *harder*,
    -- not earlier; a scaling lineup groups even later.
    if pushers >= 2 and pushers > splitters then
        PUSH_BOOST_BASE = 0.90
    elseif splitters >= 2 and splitters > pushers then
        GATE_TIME       = 25 * 60
        PUSH_BOOST_BASE = 0.82
    end

    if bDebugMode then
        print('[TeamCoord] draft: pushers='..pushers..' splitters='..splitters
            ..' -> gate='..GATE_TIME..' pushBase='..PUSH_BOOST_BASE)
    end
end

-- Precondition: the coordinator engages ONLY past GATE_TIME (>= 20 min) with at
-- least MIN_COORD_ALLIES alive. At full strength it runs the whole priority list;
-- down a man (4 alive) it stays on ONLY to defend / disengage / press a confirmed
-- lead, and otherwise hands back to individual logic. Priority order:
--   * bloodied, no lead    -> DISENGAGE (pull out before we feed)
--   * base emergency        -> DEFEND together on the threatened lane
--   * pushing + 1 enemy near  -> GANK him; 2+ near -> FIGHT (stand down, default AI)
--   * sustained 2-man+ lead  -> SIEGE (if a rax is exposed) else PUSH, sized to the lead
--   * team scattered         -> ASSEMBLE at the group centroid before engaging
--   * grouped, no target     -> OUTPOST if one is available, else GANK-rally
--   * otherwise              -> GANK the most important reachable enemy hero
function X.GetPlan()
    local now = DotaTime()
    if now - lastPlanTime < PLAN_TTL then return state end
    lastPlanTime = now

    ConfigureFromDraft()

    local gs = GlobalCache.getGlobalGameState()
    local enemyAlive = gs.aliveEnemyCount
    local allyAlive  = gs.aliveAllyCount
    local prevPhase  = state.phase

    local defLane, defDesire = J.GetMostDefendLaneDesire()
    state.initiator = nil  -- only meaningful during GANK; UpdateInitiation may set it
    state.assemble  = nil  -- only meaningful during ASSEMBLE

    if gs.currentTime < GATE_TIME or allyAlive < MIN_COORD_ALLIES then
        -- Not past the gate, or too few alive to coordinate: coordinator stays off.
        advantageSince = nil
        state.phase, state.target, state.lane = 'IDLE', nil, nil
    else
        -- Down a man (4 alive): restrict to defence / disengage / confirmed-lead
        -- pressure below; never open an even fight short-handed.
        local downAMan = allyAlive < 5
        -- Track how long we've held a >=2-man lead; a buyback / instant respawn
        -- pops enemyAlive back up and resets this before the confirm window.
        local enoughDown = (5 - enemyAlive) >= ADVANTAGE_MIN_DOWN
        advantageSince = enoughDown and (advantageSince or now) or nil
        local pushConfirmed = enoughDown and (now - advantageSince) >= ADVANTAGE_CONFIRM_SEC

        if not pushConfirmed and AvgAllyHP() < DISENGAGE_HP then
            -- Even/losing fight and the team is bloodied: pull out before we feed.
            state.phase, state.target, state.lane = 'DISENGAGE', nil, nil
        elseif defDesire >= DEFEND_THREAT or (OurRaxDown() and defDesire >= 0.5) then
            -- A high-value building is under threat -- or the enemy is mega-pushing
            -- us -- so everyone collapses to clear the lane and counter.
            state.phase, state.target, state.lane = 'DEFEND', nil, defLane
        elseif pushConfirmed then
            local near = EnemiesNearTeam()
            if #near == 1 then
                -- A lone enemy wandered into our push: collapse and kill him together.
                state.phase, state.target, state.lane = 'GANK', near[1], nil
                UpdateInitiation(state.target, now)
            elseif #near >= 2 then
                -- A real fight is on our doorstep: stop pushing and let each bot's
                -- own combat AI handle it (the attack override already focus-fires).
                state.phase, state.target, state.lane = 'FIGHT', nil, nil
            else
                -- No enemies near. Only commit to a done lane when finishing:
                --   mega (all rax down) -> end mid; a rax exposed -> siege it;
                -- otherwise advance a lane that still has towers to take.
                state.target = nil
                if AllEnemyRaxDown() then
                    state.phase, state.lane, state.pushBoost = 'SIEGE', PREFERRED_LANE, SIEGE_BOOST
                elseif AnyRaxExposed() then
                    state.phase, state.lane, state.pushBoost = 'SIEGE', ChooseSiegeLane(), SIEGE_BOOST
                else
                    state.phase, state.lane, state.pushBoost = 'PUSH', ChoosePushLane(), PushBoostFor(allyAlive, enemyAlive)
                end
            end
        elseif downAMan then
            -- Down a man with no *confirmed* lead and no emergency: don't start an even
            -- fight. Hand back to individual logic (farm / defend / regroup). NOTE: we do
            -- NOT reset advantageSince here -- the confirm timer must keep accumulating so
            -- that if the lead does confirm, the pushConfirmed branch above presses it.
            state.phase, state.target, state.lane = 'IDLE', nil, nil
        else
            local centroid, spread = TeamCentroidAndSpread()
            if centroid ~= nil and spread > ASSEMBLE_SPREAD then
                -- Too spread out to fight: regroup at the centroid first.
                state.phase, state.target, state.lane = 'ASSEMBLE', nil, nil
                state.assemble = centroid
            else
                local target = PickFocusTarget()
                if target == nil and OutpostAvailable() then
                    -- Grouped with no pickoff on offer: grab an outpost together.
                    state.phase, state.target, state.lane = 'OUTPOST', nil, nil
                else
                    -- Hunt for a (second) pickoff; nil target -> GANK-rally to mid.
                    state.phase, state.target, state.lane = 'GANK', target, nil
                    UpdateInitiation(state.target, now)
                end
            end
        end
    end

    if bDebugMode and state.phase ~= prevPhase then
        print('[TeamCoord] '..prevPhase..' -> '..state.phase
            ..' (allies '..allyAlive..' vs enemies '..enemyAlive..')')
    end

    return state
end

local FOCUS_SHARE_RANGE = 1600  -- a bot only defers to the shared target if it's this close

-- Convenience accessors for the desire hooks.
function X.GetGankTarget()
    local plan = X.GetPlan()
    if plan.phase == 'GANK' and J.IsValidHero(plan.target) and J.CanBeAttacked(plan.target) then
        return plan.target
    end
    return nil
end

-- Authoritative focus-fire target for attack mode: while ganking, every bot in
-- range of the shared target commits to it, so kills land faster. Bots out of
-- range fall back to their own scoring (don't abandon a closer valid target).
function X.GetFocusTarget(bot)
    local plan = X.GetPlan()
    if plan.phase ~= 'GANK' then return nil end
    local t = plan.target
    if J.IsValidHero(t) and J.CanBeAttacked(t)
    and GetUnitToUnitDistance(bot, t) <= FOCUS_SHARE_RANGE then
        return t
    end
    return nil
end

function X.GetPushLane()
    local plan = X.GetPlan()
    if plan.phase == 'PUSH' or plan.phase == 'SIEGE' then return plan.lane end
    return nil
end

function X.GetPushBoost()
    return X.GetPlan().pushBoost
end

function X.GetDefendLane()
    local plan = X.GetPlan()
    if plan.phase == 'DEFEND' then return plan.lane end
    return nil
end

function X.ShouldDisengage()
    return X.GetPlan().phase == 'DISENGAGE'
end

function X.ShouldTakeOutpost()
    return X.GetPlan().phase == 'OUTPOST'
end

-- Team Roshan call. A parallel signal (not a GetPlan phase, to avoid destabilizing the
-- tested FSM): fires only in a safe window -- past the Rosh gate, Rosh up, not short-
-- handed, at least parity, and NOT already committed to a push/defend/fight. mode_roshan
-- keeps all its own safety gates (DPS, inventory, enemies near the pit); this just pulls
-- farmers/pushers to the pit so the team takes it together instead of trickling in.
function X.ShouldRoshan()
    local plan = X.GetPlan()
    if plan.phase ~= 'IDLE' and plan.phase ~= 'GANK'
       and plan.phase ~= 'ASSEMBLE' and plan.phase ~= 'OUTPOST' then
        return false
    end
    local gs = GlobalCache.getGlobalGameState()
    if gs.currentTime < ROSHAN_GATE_TIME then return false end
    if gs.aliveAllyCount < MIN_COORD_ALLIES then return false end
    if gs.aliveAllyCount < gs.aliveEnemyCount then return false end
    return J.IsRoshanAlive()
end

-- Staging point to regroup at while the team is too spread out to fight.
function X.GetAssemblePoint()
    local plan = X.GetPlan()
    if plan.phase == 'ASSEMBLE' then return plan.assemble end
    return nil
end

-- Rally point while ganking with no reachable target: pull the pack to mid to
-- apply pressure and hunt for a pick rather than split-farming.
function X.GetGankRally()
    local plan = X.GetPlan()
    if plan.phase == 'GANK' and plan.target == nil then
        return GetLaneFrontLocation(GetTeam(), LANE_MID, 0)
    end
    return nil
end

-- A scaling carry / split-pusher that wants to keep farming late rather than be
-- forced to group. Used to exempt these heroes from the late-game farm cap.
function X.IsSplitPusher(bot)
    return SPLIT_HEROES[bot:GetUnitName()] == true
end

-- True for every ganker except the designated initiator, while the team waits
-- for that initiator to commit. Fail-open: false whenever no initiator is primed.
function X.ShouldHoldForInitiation(bot)
    local plan = X.GetPlan()
    if plan.phase ~= 'GANK' or plan.initiator == nil then return false end
    return plan.initiator ~= bot
end

return X
