if GetScriptDirectory == nil then GetScriptDirectory = function () return "bots" end end
local Utils = require( GetScriptDirectory()..'/FunLib/utils' )

local Dota2Teams = { }

Dota2Teams.defaultPostfix = 'OHA.E' -- Open Hyper AI + E
Dota2Teams.maxTeamSize = 12 -- e.g. for 12 v 12

-- List should have a least 4 teams for better performance.
local defaultTeams = {
    {players = {"James", "Elena", "Marco", "Sofi", "Liam"}},
    {players = {"Oliver", "Anna", "Lucas", "Zoe", "Mateo"}},
    {players = {"Emma", "Ben", "Chloe", "Love", "Maya"}},
    {players = {"Alex", "Nora", "Dan", "Freya", "Jules"}},
    {players = {"Chris", "Seth", "Bella", "Gabe", "Hope"}},
    {players = {"Leo", "Mia", "Henry", "Aria", "Owen"}},
    {players = {"Lottie", "Caleb", "Lily", "Joel", "Penny"}},
    {players = {"Jack", "Nova", "Luke", "Hannah", "Ryan"}},
    {players = {"Ella", "Nate", "Lolly", "Isaac", "Grace"}},
    {players = {"Levi", "Bill", "Sam", "Tori", "Glen"}},
    {players = {"Zoe", "Elly", "Stella", "Aaron", "Hazel"}},
    {players = {"David", "Aurora", "Adam", "Ivy", "Thomas"}},
    {players = {"Felix", "Clara", "Xavier", "Sienna", "Gavin"}},
    {players = {"Naomi", "Kim", "Violet", "Miles", "Alice"}},
    {players = {"Robert", "Melody", "Tris", "Rita", "Bob"}},
    {players = {"Ruby", "Jasper", "Iris", "Mickael", "Maddy"}},
    {players = {"Simon", "Eva", "Elias", "Lydia", "Declan"}},
    {players = {"Autumn", "Judy", "Vivian", "Damian", "Cora"}},
    {players = {"Catherine", "Jade", "Elliot", "Gwen", "Emmett"}},
    {players = {"June", "Arthur", "Margot", "Oscar", "Delia"}},
    {players = {"Tobias", "Dean", "Graham", "Fiona", "Jude"}},
}

local addTeamMembers = {
   "Rick", "Leon", "Maeve", "Victor", "Addy",
   "Gideon", "Camila", "Dante", "Gemma", "Kian",
   "Rosie", "Calvin", "Eliza", "Brody", "Tessa",
   "Tobias", "Dean", "Graham", "Fiona", "Jude"
}

local function generateTeam(overrides)
    local playerList = { }
    local overriddenNames = { }
    local randomNum = 0
    repeat
        randomNum = RandomInt(1, #defaultTeams)
    until randomNum % 2 == GetTeam() - 2
    playerList = Utils.MergeLists(defaultTeams[randomNum].players, addTeamMembers)
    if overrides and #overrides > 0 then
        for i = 1, #overrides do
            if overrides[i] and overrides[i] ~= 'Random' then
                playerList[i] = overrides[i]
                table.insert(overriddenNames, overrides[i])
            end
        end
    end

    local team = { }
    for i = 1, Dota2Teams.maxTeamSize do
        local pName = table.remove(playerList, 1)
        if Utils.HasValue(overriddenNames, pName) then
            table.insert(team, pName)
        else
            table.insert(team, pName ..' '.. Dota2Teams.defaultPostfix ..' ('.. i ..')')
        end
    end
    return team
end

--[[
    Example of overrides arg with specific player names for Radiant:
    local playerNameOverrides = {
        Radiant = {"p1", "p2", "p3", "p4", "p5"}
    }
]]
function Dota2Teams.generateTeams(overrides)
    local radiantOverrides = overrides and overrides.Radiant or {}
    local direOverrides = overrides and overrides.Dire or {}

    local radiantTeam = generateTeam(radiantOverrides)
    local direTeam = generateTeam(direOverrides)

    return {
        Radiant = radiantTeam,
        Dire = direTeam
    }
end

return Dota2Teams
