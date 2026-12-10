---@class AddonEnv
local _addon = select(2, ...);

-- World of Warcraft: Forever carries Midnight's secret-value rules: while the player is in
-- combat (and during encounters, Mythic+ and PvP matches, and on some maps) aura data and most
-- player stats come back as secret values that addon code cannot compare or do arithmetic with;
-- the aura API even raises an error. What is hidden under which restriction is not documented, and
-- a restriction can last a whole raid. So a read is tried whenever its event fires, restricted or
-- not, and only what comes back secret (or is refused with an error) is skipped: the last value that
-- could be read stays, and everything skipped is read again when combat ends, when a restriction
-- lifts, and every few seconds out of combat.

local combat = {};
_addon.combat = combat;

---@type (fun():nil)[]
local resyncHandlers = {};
local resyncPending = false;

---What has not been read since the addon was loaded. After a UI reload or a login where the game hides
---it the addon starts without, and its numbers are wrong until the read works; the tooltip says so.
---@type table<string, boolean>
local unread = { stats = true, talents = true, auras = true };
local UNREAD_ORDER = { "stats", "talents", "auras" };

-- Addon restrictions that hide game state (all but Chat, which only limits addon messages).
local RESTRICTION_TYPES = {};
if Enum.AddOnRestrictionType then
    for name, value in pairs(Enum.AddOnRestrictionType) do
        if name ~= "Chat" then RESTRICTION_TYPES[#RESTRICTION_TYPES + 1] = value end
    end
end

---Call a restriction query; false if it doesn't exist or fails.
---@param fn function|nil
---@return boolean
local function Query(fn, ...)
    if not fn then return false end
    local ok, result = pcall(fn, ...);
    return ok and result == true;
end

---True in combat, or while an addon restriction (combat, encounter, Mythic+, PvP match, restricted map)
---is active: game state may be hidden then. Reads are still tried, but with errors caught.
---@return boolean
function combat.IsRestricted()
    if InCombatLockdown() == true then return true end
    local isActive = C_RestrictedActions and C_RestrictedActions.IsAddOnRestrictionActive;
    for _, restrictionType in ipairs(RESTRICTION_TYPES) do
        if Query(isActive, restrictionType) then return true end
    end
    return false;
end

---True while aura data is secret; the aura API raises an error for addon code then. The client's own
---answer counts where it gives one: a restriction does not have to hide auras (a raid out of combat).
---@return boolean
function combat.AurasRestricted()
    local shouldBeSecret = C_Secrets and C_Secrets.ShouldAurasBeSecret;
    if shouldBeSecret then
        local ok, result = pcall(shouldBeSecret);
        if ok then
            return result == true;
        end
    end
    return combat.IsRestricted();
end

---Register a function that re-reads game state. Called after combat if anything was skipped.
---@param fn fun():nil
function combat.OnResync(fn)
    table.insert(resyncHandlers, fn);
end

---Remember that a read was skipped because of combat restrictions.
function combat.MarkStale()
    resyncPending = true;
end

---A kind of game state has been read.
---@param what "stats"|"talents"|"auras"
function combat.MarkRead(what)
    unread[what] = nil;
end

---The kinds of game state not read since the addon was loaded; nil if all of it was.
---@return string[]|nil
function combat.Unread()
    if next(unread) == nil then
        return nil;
    end
    local list = {};
    for _, what in ipairs(UNREAD_ORDER) do
        if unread[what] then
            list[#list + 1] = what;
        end
    end
    return list;
end

---Re-read everything now (after combat, when a restriction lifts, and by the slash commands).
---@param quiet boolean|nil For a retry that may read nothing: leave it to the reads to trigger an update.
function combat.Resync(quiet)
    resyncPending = false;
    for _, fn in ipairs(resyncHandlers) do
        fn();
    end
    if not quiet then
        _addon.util.PrintDebug("Resynced game state");
        _addon:TriggerUpdate();
    end
end

_addon.events.Register("PLAYER_REGEN_ENABLED", function()
    if resyncPending then
        combat.Resync();
    end
end);

-- A restriction lifted, possibly out of combat (end of a Mythic+ run or PvP match). What another one
-- still hides is skipped again and stays pending.
if Enum.AddOnRestrictionState then
    _addon.events.Register("ADDON_RESTRICTION_STATE_CHANGED", function(_, state)
        if state == Enum.AddOnRestrictionState.Inactive and resyncPending then
            combat.Resync();
        end
    end);
end

-- A skipped read has no event of its own to follow it: the value came back secret while no restriction was
-- reported (see stats.lua), or the UI was loaded where the game hides it. Retry every few seconds out of
-- combat, so the numbers never stay stale or empty until the next fight ends.
if C_Timer and C_Timer.NewTicker then
    C_Timer.NewTicker(5, function()
        if resyncPending and InCombatLockdown() ~= true then
            combat.Resync(true);
        end
    end);
end

_addon:RegisterSlashCommand("resync", function()
    _addon.util.PrintWarn("Re-reading stats, auras and talents.");
    combat.Resync();
end);

-- What the game hides right now, for reports about wrong numbers in an instance or in combat.
_addon:RegisterSlashCommand("secrets", function()
    local IsSecret = _addon.api.IsSecret;

    local active = {};
    local isActive = C_RestrictedActions and C_RestrictedActions.IsAddOnRestrictionActive;
    for name, value in pairs(Enum.AddOnRestrictionType or {}) do
        if Query(isActive, value) then active[#active + 1] = name end
    end
    table.sort(active);

    ---@param read fun():any
    ---@return string
    local function State(read)
        local ok, value = pcall(read);
        if not ok then return "refused" end
        if IsSecret(value) then return "secret" end
        return "readable";
    end

    _addon.util.PrintWarn("What the game hides right now:");
    print(("  In combat: %s. Restrictions: %s. Auras secret, says the client: %s."):format(
        InCombatLockdown() == true and "yes" or "no",
        #active > 0 and table.concat(active, ", ") or "none",
        Query(C_Secrets and C_Secrets.ShouldAurasBeSecret) and "yes" or "no"));
    print(("  Spell power: %s. Healing: %s. Spell crit: %s. Max mana: %s. Mana regen: %s."):format(
        State(function() return GetSpellBonusDamage(2) end),
        State(function() return GetSpellBonusHealing() end),
        State(function() return GetSpellCritChance(2) end),
        State(function() return UnitPowerMax("player", 0) end),
        State(function() return GetManaRegen() end)));
    print(("  Buffs: %s. Talents: %s."):format(
        State(function()
            local aura = C_UnitAuras.GetAuraDataByIndex("player", 1, "HELPFUL");
            if IsSecret(aura) or aura == nil then return aura end
            return aura.spellId;
        end),
        _addon.CanReadTalents and _addon.CanReadTalents() and "readable" or "not readable"));

    combat.Resync();
    local missing = combat.Unread();
    print("  Not read since the UI was loaded: " .. (missing and table.concat(missing, ", ") or "nothing, all of it was read"));
end);
