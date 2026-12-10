---@class AddonEnv
local _addon = select(2, ...);
local combat = _addon.combat;
local GetSpellName = _addon.api.GetSpellName;
local IsSecret = _addon.api.IsSecret;

-- Forever's class talent trees are regular trait trees (the Mainline talent system), so
-- they are read through C_SpecializationInfo / C_Traits. Addon talent data is keyed by the rank-1
-- spell ID of the talent (TraitDefinition.SpellID), which survives Blizzard moving talents
-- around the tree.

---@class InternalTalentData
---@field spellId integer rank-1 spell ID of the talent
---@field name string identifier used for the applied effects
---@field addonData TalentDataRawEntry

---@type table<integer, InternalTalentData> tracked talents by rank-1 spell ID
local trackedTalents = {};
---@type table<integer, integer> rank currently applied per tracked spell ID
local appliedRanks = {};
---@type table<integer, integer> last read rank for every talent in the active config
local currentRanks = {};
local talentDataCreated = false;
local retriesLeft = 20;

---Build the lookup from the generated talent data.
local function SetupTalentData()
    trackedTalents = {};
    for _, v in ipairs(_addon.talentDataRaw or {}) do
        assert(v.spellId, "Talent data entry without spellId!");
        local name = v.name or GetSpellName(v.spellId) or ("Talent" .. v.spellId);
        trackedTalents[v.spellId] = { spellId = v.spellId, name = name, addonData = v };
    end
    talentDataCreated = true;
    _addon.util.PrintDebug("Tracking " .. #(_addon.talentDataRaw or {}) .. " talents");
end

---Trait config ID of the active talent spec group.
-- Forever keeps classic dual spec (spec groups 1 and 2). Addons already running on Forever
-- (StatLogic, RatingBuster) get the config through C_SpecializationInfo; C_ClassTalents is
-- only a fallback because other addons treat it as optional on non-retail clients.
---@return integer|nil configID
---@return string|nil source which API returned it, for /sc debugtalents
local function GetActiveTraitConfigID()
    local specInfo = C_SpecializationInfo;
    if specInfo and specInfo.GetActiveSpecGroup and specInfo.GetCombatConfigIDForSpecGroup then
        local specGroup = specInfo.GetActiveSpecGroup();
        local configID = specGroup and specInfo.GetCombatConfigIDForSpecGroup(specGroup);
        if configID then return configID, "C_SpecializationInfo (spec group " .. specGroup .. ")" end
    end
    if C_ClassTalents and C_ClassTalents.GetActiveConfigID then
        local configID = C_ClassTalents.GetActiveConfigID();
        if configID then return configID, "C_ClassTalents" end
    end
    return nil, nil;
end

---Read rank per rank-1 spell ID from the active trait config.
---@return table<integer, integer>|nil ranks nil if the talent API isn't ready yet
local function ReadTraitRanks()
    if not C_Traits then return nil end

    local configID = GetActiveTraitConfigID();
    if not configID then return nil end

    local configInfo = C_Traits.GetConfigInfo(configID);
    if not configInfo or not configInfo.treeIDs then return nil end

    local ranks = {};
    for _, treeID in ipairs(configInfo.treeIDs) do
        local nodeIDs = C_Traits.GetTreeNodes(treeID);
        if nodeIDs then
            for _, nodeID in ipairs(nodeIDs) do
                local nodeInfo = C_Traits.GetNodeInfo(configID, nodeID);
                if nodeInfo then
                    local entryID, rank;
                    if nodeInfo.activeEntry then
                        entryID = nodeInfo.activeEntry.entryID;
                        rank = nodeInfo.activeEntry.rank or nodeInfo.activeRank;
                    elseif nodeInfo.entryIDs and nodeInfo.entryIDs[1] then
                        entryID = nodeInfo.entryIDs[1];
                        rank = nodeInfo.activeRank or nodeInfo.ranksPurchased;
                    end
                    -- Talent data is not known to turn secret. If it does, nothing here can use it.
                    if IsSecret(rank) or IsSecret(entryID) then return nil end
                    rank = rank or 0;

                    if entryID and rank > 0 then
                        local entryInfo = C_Traits.GetEntryInfo(configID, entryID);
                        local defID = entryInfo and entryInfo.definitionID;
                        local defInfo = defID and C_Traits.GetDefinitionInfo(defID);
                        local spellID = defInfo and defInfo.spellID;
                        if IsSecret(spellID) then return nil end
                        if spellID then
                            ranks[spellID] = rank;
                        end
                    end
                end
            end
        end
    end

    return ranks;
end

---Value of a talent effect at a given rank.
---@param effect table
---@param rank integer
---@return number|nil
local function TalentEffectValue(effect, rank)
    if effect.values then
        -- Rank counts can differ from the data the addon was generated with; clamp instead of erroring.
        return effect.values[math.min(rank, #effect.values)];
    end
    return effect.perPoint * rank;
end

---Apply or remove the effects of a talent at a rank.
---@param talent InternalTalentData
---@param rank integer
---@param apply boolean
local function SetTalentEffects(talent, rank, apply)
    local idName = talent.name .. rank;
    _addon.util.PrintDebug((apply and "Add talent rank " or "Remove talent rank ") .. idName);
    for k, effect in ipairs(talent.addonData.effects) do
        local value = TalentEffectValue(effect, rank);
        if value == nil then
            _addon.util.PrintError("Talent def for " .. idName .. " has no value!");
        else
            local useName = (k > 1) and idName .. "-" .. k or idName;
            if apply then
                _addon:ApplyAuraEffect(useName, effect, value, -1, true);
            else
                _addon:RemoveAuraEffect(useName, effect, value, -1, true);
            end
        end
    end
end

--- Update player talents.
local function UpdateTalents()
    if not talentDataCreated then
        SetupTalentData();
    end

    -- Read under a restriction as well. Talents can't change in combat, but after a UI reload or a login
    -- inside a raid or dungeon the addon has none, and the restriction there can last until the player leaves.
    local ok, ranks = pcall(ReadTraitRanks);
    if not ok then
        _addon.util.PrintDebug("Reading talents failed: " .. tostring(ranks));
        ranks = nil;
    end
    if not ranks then
        if combat.IsRestricted() then
            -- Hidden for now, or not loaded yet: the resync tries again.
            combat.MarkStale();
        elseif retriesLeft > 0 then
            retriesLeft = retriesLeft - 1;
            _addon.util.PrintDebug("Talent data not available yet, retrying.");
            C_Timer.After(3, UpdateTalents);
        else
            _addon.util.PrintError("Could not read talents from the talent API.");
        end
        return;
    end
    retriesLeft = 20;
    currentRanks = ranks;
    combat.MarkRead("talents");

    _addon.util.PrintDebug("Updating talents");

    for spellId, talent in pairs(trackedTalents) do
        local newRank = ranks[spellId] or 0;
        local oldRank = appliedRanks[spellId];

        if oldRank ~= nil and oldRank ~= newRank then
            SetTalentEffects(talent, oldRank, false);
            appliedRanks[spellId] = nil;
        end

        if newRank > 0 and appliedRanks[spellId] == nil then
            SetTalentEffects(talent, newRank, true);
            appliedRanks[spellId] = newRank;
        end
    end

    _addon:TriggerUpdate();
end

---Return current rank for a talent given its rank-1 spell ID (0 if not taken or unknown).
---@param spellId integer
---@return integer
function _addon:GetTalentRankBySpellId(spellId)
    return currentRanks[spellId] or 0;
end

---Whether talents can be read right now (/sc secrets).
---@return boolean
function _addon.CanReadTalents()
    local ok, ranks = pcall(ReadTraitRanks);
    return ok and ranks ~= nil;
end

_addon.events.Register("PLAYER_ENTERING_WORLD", function() UpdateTalents() end);
_addon.events.Register("TRAIT_CONFIG_UPDATED", function() UpdateTalents() end);
_addon.events.Register("TRAIT_CONFIG_LIST_UPDATED", function() UpdateTalents() end);
_addon.events.Register("ACTIVE_COMBAT_CONFIG_CHANGED", function() UpdateTalents() end);
_addon.events.Register("PLAYER_TALENT_UPDATE", function() UpdateTalents() end);
_addon.events.Register("ACTIVE_TALENT_GROUP_CHANGED", function() UpdateTalents() end);
combat.OnResync(UpdateTalents);

_addon:RegisterSlashCommand("debugtalents", function()
    _addon.util.PrintWarn("Updating talents with debug output!");
    local debugSetting = SpellCalc_settings.debug;
    SpellCalc_settings.debug = true;
    SetupTalentData();
    local configID, source = GetActiveTraitConfigID();
    print(("  Talent config: %s (from %s)"):format(tostring(configID), tostring(source)));
    UpdateTalents();
    for spellId, talent in pairs(trackedTalents) do
        print(("  %s (%d): rank %d"):format(talent.name, spellId, currentRanks[spellId] or 0));
    end
    SpellCalc_settings.debug = debugSetting;
end);
