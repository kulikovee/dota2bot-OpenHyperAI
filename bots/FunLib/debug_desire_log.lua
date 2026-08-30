-- Read-only desire / coordination instrumentation.
--
-- Once per second per bot it prints the winning mode + desire, HP, current attack
-- target, and the shared team-coordination phase. Purpose: validate mode arbitration
-- in a real lobby without guessing -- does DISENGAGE actually win over attack (R10)?
-- does coordination drop the instant a hero dies (R2)? do bots converge on one
-- focus target (R1/R8)? It changes NO behavior; it only reads state and prints.
--
-- Toggle: flip ENABLED to ( 1 == 1 ) to log, ( 1 == 10 ) to silence. Output lands in
-- the match console log (console.<matchid>.log). Turn it OFF once you've gathered a run.
--
-- Grep a single hero to read one bot's timeline, e.g.:  grep 'DZLOG.* sniper' console.*.log

local X = {}

local ENABLED      = ( 1 == 1 )
local LOG_INTERVAL = 1.0

local TeamCoord = require(GetScriptDirectory()..'/FunLib/aba_team_coordination')

-- Build defensively: a BOT_MODE_* constant that doesn't exist in this engine build
-- would be nil, and a nil key in a table constructor throws. reg() skips those.
local MODE_NAMES = {}
local function reg(k, v) if k ~= nil then MODE_NAMES[k] = v end end
reg(BOT_MODE_NONE,             'NONE')
reg(BOT_MODE_LANING,           'LANING')
reg(BOT_MODE_ATTACK,           'ATTACK')
reg(BOT_MODE_ROAM,             'ROAM')
reg(BOT_MODE_TEAM_ROAM,        'TEAM_ROAM')
reg(BOT_MODE_RETREAT,          'RETREAT')
reg(BOT_MODE_FARM,             'FARM')
reg(BOT_MODE_DEFEND_ALLY,      'DEFEND_ALLY')
reg(BOT_MODE_DEFEND_TOWER_TOP, 'DEF_TOP')
reg(BOT_MODE_DEFEND_TOWER_MID, 'DEF_MID')
reg(BOT_MODE_DEFEND_TOWER_BOT, 'DEF_BOT')
reg(BOT_MODE_PUSH_TOWER_TOP,   'PUSH_TOP')
reg(BOT_MODE_PUSH_TOWER_MID,   'PUSH_MID')
reg(BOT_MODE_PUSH_TOWER_BOT,   'PUSH_BOT')
reg(BOT_MODE_ASSEMBLE,         'ASSEMBLE')
reg(BOT_MODE_ROSHAN,           'ROSHAN')
reg(BOT_MODE_WARD,             'WARD')
reg(BOT_MODE_RUNE,             'RUNE')
reg(BOT_MODE_OUTPOST,          'OUTPOST')
reg(BOT_MODE_SECRET_SHOP,      'SECRET_SHOP')
reg(BOT_MODE_SIDE_SHOP,        'SIDE_SHOP')
reg(BOT_MODE_ITEM,             'ITEM')
reg(BOT_MODE_EVASIVE_MANEUVERS,'EVASIVE')

local function ModeName(m)
	return MODE_NAMES[m] or ('#'..tostring(m))
end

local function ShortHero(u)
	if u == nil then return '-' end
	local n = u:GetUnitName()
	if n == nil then return '-' end
	return (n:gsub('npc_dota_hero_', ''))
end

function X.Log(bot)
	if not ENABLED or bot == nil then return end

	local now = DotaTime()
	if bot.lastDesireLogTime ~= nil and now - bot.lastDesireLogTime < LOG_INTERVAL then return end
	bot.lastDesireLogTime = now

	local alive = bot:IsAlive()
	local hp    = bot:GetHealth() / math.max(bot:GetMaxHealth(), 1)
	local tgt   = alive and bot:GetAttackTarget() or nil
	local plan  = TeamCoord.GetPlan()

	print(string.format(
		'[DZLOG t=%.1f team=%d %s] alive=%s mode=%s des=%.2f hp=%.2f atk=%s || coord=%s lane=%s ganktgt=%s',
		now, GetTeam(), ShortHero(bot), tostring(alive),
		ModeName(bot:GetActiveMode()), bot:GetActiveModeDesire() or 0, hp, ShortHero(tgt),
		plan.phase, tostring(plan.lane), ShortHero(plan.target)
	))
end

return X
