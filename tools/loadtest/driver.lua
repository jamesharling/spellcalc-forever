-- Test driver, run after all addon files are loaded. Returns a report as one string.
-- Lines starting with FAIL make the class fail; DETAIL lines are shown with --verbose only.

local A = __ADDON_TABLE
local ADDON = __ADDON_NAME
local out = {}
local function emit(s) out[#out + 1] = s end

local function isBad(v) return type(v) == "number" and (v ~= v or v == math.huge or v == -math.huge) end

local function settle()
    __RunTimers(60)
    __TickOnUpdate(10, 0.1)  -- the addon invalidates its calculation cache from an OnUpdate script
    __RunTimers(60)
end

-- Saved settings from before the action bar text rework (version 3, percent position): must migrate. The run
-- with __FRESH (run.js) starts without saved settings, as a new installation.
if not __UNSUPPORTED and not __FRESH then
    SpellCalc_settings = { version = 3, abPosition = 50, firstStart = false }
end

-- The extra runs of run.js: the UI is loaded where the game reports a restriction, as after a UI reload
-- inside a raid. __BOOT is "readable" (out of combat: restricted, but nothing is hidden) or "secret" (in a
-- fight: stats, talents and buffs are hidden). The character is the priest the report came from.
if __BOOT then
    __RESTRICTIONS[Enum.AddOnRestrictionType.Map] = true
    __RESTRICTION_HIDES = __BOOT == "secret"
    __TALENTS_HIDDEN = __BOOT == "secret"
    __SPELL_HEALING = 653
    for spellId, rank in pairs({ [14898] = 3, [14908] = 1, [1225132] = 5 }) do
        __TALENT_TREE[#__TALENT_TREE + 1] = { spellId = spellId, maxRanks = rank }
        __TALENT_RANKS[spellId] = rank
    end
end

-- Login sequence
__FireEvent("ADDON_LOADED", ADDON)
__FireEvent("PLAYER_LOGIN")
__FireEvent("PLAYER_ENTERING_WORLD", true, false)
__FireEvent("SPELLS_CHANGED")
settle()

if not A.spellInfo then
    emit("FAIL no spell data loaded for " .. __CLASS)
    return table.concat(out, "\n")
end

-- Indexing a table with a secret value raises an error on the client; make the addon's lookup tables do the
-- same here (see __TrapSecretKeys in wow_env.lua).
for _, t in pairs({ A.spellInfo, A.aurasPlayer, A.aurasTarget, A.enchantData, A.itemEffects, A.itemSetData, A.setItemData,
    A.levelDefaultArmor, A.CONST.JUDGEMENT_IDS, A.CONST.STANCE_SPELLS, A.Target and A.Target.resistanceBase }) do
    __TrapSecretKeys(t)
end
for _, t in pairs(A.stats or {}) do
    if type(t) == "table" then
        __TrapSecretKeys(t)
        for _, inner in pairs(t) do __TrapSecretKeys(inner) end
    end
end

if __UNSUPPORTED then
    -- Warrior, hunter and rogue have no data; the addon disables its events for them. The tooltip hook is
    -- still registered, so it must cope with any spell.
    local hooks = 0
    for _, pc in ipairs(__TOOLTIP_POSTCALLS) do
        if pc.kind == Enum.TooltipDataType.Spell then
            hooks = hooks + 1
            for _, id in ipairs({ 133, 116, 6603, 78, 1752 }) do
                GameTooltip:ClearLines()
                local ok, err = xpcall(pc.fn, debug.traceback, GameTooltip, { id = id, type = Enum.TooltipDataType.Spell })
                if not ok then emit("FAIL tooltip hook error on spell " .. id .. ": " .. tostring(err):gsub("\n.*", "")) end
                if GameTooltip:NumLines() > 0 then emit("FAIL tooltip hook added lines for an unsupported class") end
            end
        end
    end
    local itemSpells = 0
    for _ in pairs(A.itemUseSpells or {}) do itemSpells = itemSpells + 1 end
    if itemSpells > 0 then emit("FAIL item use spells loaded for an unsupported class") end
    -- The slash commands are there too, with no settings (a new account whose first character is a warrior).
    for _, command in ipairs({ "", "debug", "debugtalents", "resync", "secrets", "info", "cs 133" }) do
        local ok, err = xpcall(SlashCmdList.SPELLCALC, debug.traceback, command)
        if not ok then emit("FAIL /sc " .. command .. " raises an error for an unsupported class: " .. tostring(err):gsub("\n.*", "")) end
    end
    emit(("unsupported class: %d spells in data, %d tooltip hooks ran without adding lines"):format(next(A.spellInfo) and 1 or 0, hooks))
    return table.concat(out, "\n")
end

local spellIds = {}
for id in pairs(A.spellInfo) do spellIds[#spellIds + 1] = id end
table.sort(spellIds)

local EFFECT_FIELDS = { "min", "max", "avg", "minCrit", "maxCrit", "avgCrit", "avgCombined", "avgAfterMitigation",
    "perSec", "perResource", "doneToOom", "spellPower", "effectivePower", "effectiveSpCoef", "modBase", "modBonus" }
local SPELL_FIELDS = { "critChance", "critMult", "hitChance", "effectiveCost", "effCastTime", "avgResist", "gcd" }

---Calculate one spell and validate the numbers.
---@return string status ok|nil|error|bad
---@return any detail
local function checkSpell(id)
    local ok, cs = xpcall(SpellCalc.GetSpell, debug.traceback, id)
    if not ok then return "error", cs end
    if not cs then return "nil" end
    for _, f in ipairs(SPELL_FIELDS) do
        if isBad(cs[f]) then return "bad", ("%s = %s"):format(f, tostring(cs[f])) end
    end
    for i, e in ipairs(cs.effects or {}) do
        for _, f in ipairs(EFFECT_FIELDS) do
            if isBad(e[f]) then return "bad", ("effect %d %s = %s"):format(i, f, tostring(e[f])) end
        end
        if type(e.min) == "number" and type(e.max) == "number" and e.min > e.max + 1e-6 then
            return "bad", ("effect %d min %s > max %s"):format(i, e.min, e.max)
        end
    end
    return "ok", cs
end

local spellPostCalls, macroPostCalls = {}, {}
for _, pc in ipairs(__TOOLTIP_POSTCALLS) do
    if pc.kind == Enum.TooltipDataType.Spell then spellPostCalls[#spellPostCalls + 1] = pc.fn end
    if pc.kind == Enum.TooltipDataType.Macro then macroPostCalls[#macroPostCalls + 1] = pc.fn end
end

---Run the spell tooltip hooks for a spell, return number of lines added or an error.
local function tooltipFor(id)
    GameTooltip:ClearLines()
    for _, fn in ipairs(spellPostCalls) do
        local ok, err = xpcall(fn, debug.traceback, GameTooltip, { id = id, type = Enum.TooltipDataType.Spell })
        if not ok then return nil, err end
    end
    return GameTooltip:NumLines()
end

local function name(id)
    local n = __SPELL_NAMES[id] or ("spell " .. id)
    local sub = __SPELL_SUBTEXT[id]
    return (sub and sub ~= "") and (n .. " (" .. sub .. ")") or n
end

-- The runs with __BOOT (see the login sequence). Reported from a raid after a UI reload: Renew rank 9 showed
-- 670, its base value, where the game's tooltip says 1604. The addon skipped every read while a restriction
-- was reported, so it had no spell power and no talents until the player left the raid.
if __BOOT then
    local RENEW9 = 10929
    local full = (670 + 653) * 1.10 * 1.05 * 1.05
    local function renew()
        local status, cs = checkSpell(RENEW9)
        if status ~= "ok" then return nil end
        return cs.effects[1].avg * cs.effects[1].ticks
    end
    local function warned()
        local lines, err = tooltipFor(RENEW9)
        if not lines then
            emit("FAIL tooltip error: " .. tostring(err):gsub("\n.*", ""))
            return false
        end
        return table.concat(GameTooltip.__lines, "\n"):find("hidden by the game", 1, true) ~= nil
    end
    local function show(v) return v and ("%.2f"):format(v) or "nothing" end

    local first, firstWarned = renew(), warned()
    if __BOOT == "readable" then
        emit(("UI loaded under a restriction that hides nothing: Renew rank 9 heals %s (%.2f with the stats and talents)")
            :format(show(first), full))
        if not first or math.abs(first - full) > 1e-3 then
            emit("FAIL stats and talents were not read under a restriction that hides nothing")
        end
        if firstWarned then emit("FAIL the tooltip says something was not read") end
    else
        local healing = A.stats.spellHealing
        emit(("UI loaded with stats, talents and buffs hidden: Renew rank 9 heals %s, the tooltip %s what is missing")
            :format(show(first), firstWarned and "says" or "does not say"))
        if issecretvalue(healing) or healing ~= 0 then emit("FAIL healing power is not 0 while it cannot be read") end
        if not first or math.abs(first - 670) > 1e-3 then emit("FAIL Renew rank 9 is not its base value while nothing can be read") end
        if not firstWarned then emit("FAIL the tooltip does not say that stats and talents were not counted") end

        -- The fight ends. The map's restriction stays, but nothing is hidden any more.
        __RESTRICTION_HIDES = false
        __TALENTS_HIDDEN = false
        __FireEvent("PLAYER_REGEN_ENABLED")
        settle()
        local after, afterWarned = renew(), warned()
        emit(("  once it can be read, with the restriction still reported: %s"):format(show(after)))
        if not after or math.abs(after - full) > 1e-3 then
            emit("FAIL stats and talents were not read after combat while a restriction was still reported")
        end
        if afterWarned then emit("FAIL the tooltip still says something was not read") end
    end
    return table.concat(out, "\n")
end

-- The run with __FRESH: no saved settings. The defaults are written, every spell is calculated and has a
-- tooltip, a button shows its spell's value and /sc opens the settings.
if __FRESH then
    local sv = SpellCalc_settings
    local errors, lines, slotted = 0, 0, nil
    for _, id in ipairs(spellIds) do
        local status, detail = checkSpell(id)
        if status == "error" or status == "bad" then
            errors = errors + 1
            if errors <= 3 then emit(("FAIL fresh install: %s %s: %s"):format(status, name(id), (tostring(detail):gsub("\n.*", "")))) end
        end
        if status == "ok" and not slotted and id ~= 6603 then slotted = id end
        local n, err = tooltipFor(id)
        if err then
            errors = errors + 1
            if errors <= 3 then emit(("FAIL fresh install: tooltip error %s: %s"):format(name(id), (tostring(err):gsub("\n.*", "")))) end
        else
            lines = lines + n
        end
    end
    __ACTION_SLOTS[1] = slotted
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 1)
    __TickOnUpdate(50, 0.1)
    local text = A.ActionBarValues:GetSlotText(1)
    local opened = 0
    local openToCategory = Settings.OpenToCategory
    Settings.OpenToCategory = function() opened = opened + 1 end
    local ok, err = xpcall(SlashCmdList.SPELLCALC, debug.traceback, "")
    Settings.OpenToCategory = openToCategory
    emit(("fresh install: settings version %s, %d spells with %d tooltip lines, %s shows %s on a button, /sc opened the settings %d times"):format(
        tostring(type(sv) == "table" and sv.version), #spellIds, lines, name(slotted or 0), tostring(text), opened))
    if type(sv) ~= "table" or type(sv.version) ~= "number" or sv.version < 4 or sv.abAnchor == nil or type(sv.assumedTargetAuras) ~= "table" then
        emit("FAIL fresh install: the default settings are not written")
    end
    if lines == 0 or not text or text == "" then emit("FAIL fresh install: no tooltip lines or no value on the button") end
    if not ok or opened ~= 1 then emit("FAIL fresh install: /sc doesn't open the settings: " .. (tostring(err):gsub("\n.*", ""))) end
    return table.concat(out, "\n")
end

-- The run with __BARS = "ELVUI" (see wow_env.lua): ElvUI's bars 1-10 and 13-15 instead of the stock bars. Bars
-- 13-15 are action pages 13-15 (slots 145-180); bar 1 pages through ElvUI's state-page attribute (a druid's forms).
if __BARS == "ELVUI" then
    local abv = A.ActionBarValues
    local spells = {}
    for _, id in ipairs(spellIds) do
        if #spells == 3 then break end
        if id ~= 6603 and checkSpell(id) == "ok" then spells[#spells + 1] = id end
    end
    local slots = { 1, 13, 109, 145, 156, 157, 168, 169, 180 }
    for _, slot in ipairs(slots) do __ACTION_SLOTS[slot] = spells[1] end
    __ACTION_SLOTS[73], __ACTION_SLOTS[97] = spells[2], spells[3]
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    __TickOnUpdate(50, 0.1)
    local text, missing = abv:GetSlotText(1), {}
    for _, slot in ipairs(slots) do
        if not abv:GetSlotText(slot) or abv:GetSlotText(slot) == "" or abv:GetSlotText(slot) ~= text then missing[#missing + 1] = slot end
    end
    emit(("ElvUI bars: %d of %d slots show their spell's value (%s)"):format(#slots - #missing, #slots, tostring(text)))
    if not text or text == "" then emit("FAIL ElvUI bar 1 shows no value") end
    if #missing > 0 then emit("FAIL ElvUI slots without a value: " .. table.concat(missing, ", ")) end

    -- Bar 1 to page 7 (cat form), page 9 (bear form), 7 and back to 1. Bars 7 and 9 show those slots themselves.
    local expected = { [7] = abv:GetSlotText(73), [9] = abv:GetSlotText(97), [1] = text }
    local steps, wrong = {}, false
    for _, page in ipairs({ 7, 9, 7, 1 }) do
        ElvUI_Bar1:SetAttribute("state-page", page)
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
        __TickOnUpdate(20, 0.1)
        local shownText = abv:GetSlotText(1)
        steps[#steps + 1] = ("%d:%s"):format(page, tostring(shownText))
        if not shownText or shownText == "" or shownText ~= expected[page] then wrong = true end
    end
    emit(("ElvUI paging: bar 1 shows %s (pages 7 and 9 hold %s and %s)"):format(table.concat(steps, " "), tostring(expected[7]), tostring(expected[9])))
    if wrong then emit("FAIL ElvUI bar 1 doesn't show the spells of its pages") end
    return table.concat(out, "\n")
end

---Calculate all spells; returns counts and a value snapshot per spell.
local function runAll(phase)
    local counts = { ok = 0, ["nil"] = 0, error = 0, bad = 0, tooltipLines = 0, tooltipErrors = 0, noTooltip = 0 }
    local snapshot = {}
    local shown = 0
    for _, id in ipairs(spellIds) do
        local status, detail = checkSpell(id)
        counts[status] = counts[status] + 1
        if status == "ok" then
            local e = detail.effects and detail.effects[1]
            snapshot[id] = e and e.avgCombined or 0
        elseif status ~= "nil" and shown < 8 then
            shown = shown + 1
            local msg = tostring(detail):gsub("\n.*", "")
            emit(("FAIL [%s] %s %d %s: %s"):format(phase, status, id, name(id), msg))
        end
        local lines, terr = tooltipFor(id)
        if terr then
            counts.tooltipErrors = counts.tooltipErrors + 1
            if counts.tooltipErrors <= 5 then emit(("FAIL [%s] tooltip error %d %s: %s"):format(phase, id, name(id), tostring(terr):gsub("\n.*", ""))) end
        elseif lines == 0 then
            counts.noTooltip = counts.noTooltip + 1
        else
            counts.tooltipLines = counts.tooltipLines + lines
        end
    end
    emit(("[%s] %d spells: %d ok, %d not handled, %d errors, %d bad numbers; tooltips: %d errors, %d without lines, %d lines total")
        :format(phase, #spellIds, counts.ok, counts["nil"], counts.error, counts.bad, counts.tooltipErrors, counts.noTooltip, counts.tooltipLines))
    return snapshot
end

---The numbers of every spell (crit, hit, effective cost, each effect's average with crits and after mitigation),
---one string per spell, to tell whether anything changed.
local function fingerprint()
    local fp = {}
    for _, id in ipairs(spellIds) do
        local status, cs = checkSpell(id)
        if status == "ok" then
            local parts = { cs.critChance or 0, cs.hitChance or 0, cs.effectiveCost or 0 }
            for _, e in ipairs(cs.effects) do
                parts[#parts + 1] = e.avgCombined or 0
                parts[#parts + 1] = e.avgAfterMitigation or 0
            end
            for i, v in ipairs(parts) do parts[i] = ("%.6f"):format(v) end
            fp[id] = table.concat(parts, ",")
        end
    end
    return fp
end

-- Highest-level ranks of a few signature spells per class, for a readable sample.
local SAMPLES = {
    MAGE = { "Fireball", "Frostbolt", "Arcane Missiles" },
    PRIEST = { "Greater Heal", "Mind Blast", "Power Word: Shield" },
    DRUID = { "Healing Touch", "Starfire", "Rejuvenation" },
    PALADIN = { "Holy Light", "Flash of Light", "Holy Shock" },
    SHAMAN = { "Lightning Bolt", "Healing Wave", "Chain Heal" },
    WARLOCK = { "Shadow Bolt", "Immolate", "Corruption" },
}
local sampleIds = {}
for _, wanted in ipairs(SAMPLES[__CLASS] or {}) do
    local best, bestLevel
    for _, id in ipairs(spellIds) do
        local info = A.spellInfo[id]
        if __SPELL_NAMES[id] == wanted and (not bestLevel or info.spellLevel > bestLevel) then best, bestLevel = id, info.spellLevel end
    end
    if best then sampleIds[#sampleIds + 1] = best end
end

local function sampleLine(id)
    local status, cs = checkSpell(id)
    if status ~= "ok" then return status end
    local e = cs.effects[1]
    -- Spells that only trigger other spells (Holy Shock) carry the numbers in the triggered spell.
    if e.spellData and (e.avgCombined or 0) == 0 then
        cs = e.spellData
        e = cs.effects[1]
    end
    return ("%.0f-%.0f avg %.0f, crit %.1f%%"):format(e.min or 0, e.max or 0, e.avgCombined or 0, cs.critChance or 0)
end

local base = runAll("no talents")

-- node run.js --classes DRUID --dump: what the addon shows for the highest rank of every spell, to read through
-- a class' spell book. Level 60, 400 spell power, 800 attack power, no talents (see wow_env.lua).
if __DUMP then
    -- The top rank of every name: by rank number, then by spell level. Two spells can share a name and rank (a
    -- channel and the spell it triggers every tick, such as Arcane Missiles); both are printed.
    local function rankOf(id)
        return tonumber(name(id):match("%(Rank (%d+)%)")) or 0
    end
    local top = {}
    for _, id in ipairs(spellIds) do
        local n = __SPELL_NAMES[id] or ("spell " .. id)
        local cur = top[n]
        local rank, level = rankOf(id), A.spellInfo[id].spellLevel
        if not cur or rank > cur.rank or (rank == cur.rank and rank == 0 and level > cur.level) then
            top[n] = { rank = rank, level = level, ids = { id } }
        elseif rank == cur.rank and rank > 0 then
            cur.ids[#cur.ids + 1] = id
        end
    end
    local dumpIds = {}
    for _, entry in pairs(top) do
        for _, id in ipairs(entry.ids) do dumpIds[#dumpIds + 1] = id end
    end
    table.sort(dumpIds, function(a, b)
        if name(a) ~= name(b) then return name(a) < name(b) end
        return a < b
    end)
    for _, id in ipairs(dumpIds) do
        local status, cs = checkSpell(id)
        emit(("DUMP %s [%d] %s"):format(name(id), id, status == "ok" and "" or status))
        if status == "ok" then
            for i, e in ipairs(cs.effects) do
                emit(("DUMP     effect %d: %s-%s avg %s, with crits %s, ticks %s, sp coef %s, ap coef %s, flags %s")
                    :format(i, tostring(e.min), tostring(e.max), tostring(e.avg), tostring(e.avgCombined), tostring(e.ticks),
                        tostring(e.effectiveSpCoef), tostring(e.effectiveApCoef), tostring(e.effectFlags)))
            end
            tooltipFor(id)
            for _, line in ipairs(GameTooltip.__lines) do
                emit("DUMP     | " .. line:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
            end
        end
    end
end

-- The client's spell and talent hotfixes (tools/spelldata_creator/data/forever/hotfixSpells.json) are in the data:
-- values the server pushed after the build the tables were exported from. The export's values are in the messages.
do
    local function eff(id) return A.spellInfo[id] and A.spellInfo[id].effects[1] or {} end
    local function cost(id) return A.spellInfo[id] and A.spellInfo[id].baseCost end
    local function talentValues(spellId)
        for _, talent in ipairs(A.talentDataRaw or {}) do
            local e = talent.spellId == spellId and talent.effects[1]
            if e then return e.values and table.concat(e.values, "/") or tostring(e.perPoint) end
        end
        return "none"
    end
    local function check(ok, what) if not ok then emit("FAIL hotfix not in the data: " .. what) end end
    if __CLASS == "PALADIN" then
        local shock = eff(25903)
        check(shock.valueBase and shock.valueBase + shock.valueRange / 2 == 768, "Holy Shock (Rank 4) heals 768 on average (export 320)")
        check(cost(1310911) == 585 and cost(1311590) == 800 and cost(1311595) == 1070, "Light's Vigil costs 585 / 800 / 1070 mana (export 730 / 1000 / 1340)")
    elseif __CLASS == "PRIEST" then
        local penance, shield = eff(402289), eff(17)
        check(penance.valueBase == 252, "a Penance (Rank 1) volley heals 252 (export 126)")
        check(shield.valueBase == 57 and shield.valuePerLevel == 1, "Power Word: Shield (Rank 1) absorbs 57 + 1 per level (export 44 + 0.8)")
        -- The hotfix gives Power Infusion its 20% twice, once for the target and once for the priest; a unit gets one.
        check(#(A.aurasPlayer[10060] or {}) == 2, "Power Infusion counts its 20% damage and healing once")
    elseif __CLASS == "SHAMAN" then
        local riptide = A.spellInfo[408521] or {}
        check(riptide.extraTickAtApplication == true and eff(408521).coef == 0.20000000298,
            "Riptide (Rank 1) ticks once when applied and has 20% of healing power per tick (export: no extra tick, 10%)")
        check(talentValues(408498) == "1/3/5/7/9", "Maelstrom Weapon gives 1/3/5/7/9% spell hit by rank (new effect and rank curve), data " .. talentValues(408498))
    elseif __CLASS == "DRUID" then
        check(eff(1235827).weaponCoef == 1, "Lacerate (Rank 5) deals 20% weapon damage per application (export 10%)")
        check(talentValues(408248) == "7/13/20", "Eclipse gives Wrath 7/13/20% critical strike chance by rank (new effect and rank curve), data " .. talentValues(408248))
    elseif __CLASS == "MAGE" then
        local barrier = eff(11426)
        check(barrier.valueBase == 517 and barrier.valuePerLevel == 3.40000009537, "Ice Barrier (Rank 1) absorbs 517 + 3.4 per level (export 431 + 2.8)")
    elseif __CLASS == "WARLOCK" then
        check(eff(11699).valueBase == 43, "Drain Life (Rank 5) drains 43 per tick (export 39)")
    end
end

-- Paladin seals. Seal of Righteousness: the rank's base points / 100 * weapon speed * 0.85 with a one-hander or
-- * 1.2 with a two-hander, plus 7.65% or 12% of spell power. Seal of Fury: its proc's base value plus 8.2% of spell
-- power on every swing, whatever the weapon (the client's hotfix; the table export had 6 and 10% at rank 1). Seal
-- of Command: 70% of a weapon hit plus 29% of spell power. Improved Seals multiplies the Seal of Righteousness and
-- Seal of Fury procs. Judgement uses the active seal's judgement.
if __CLASS == "PALADIN" then
    local abv = A.ActionBarValues
    local function avgOf(id)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return nil, status .. ": " .. tostring(cs) end
        return cs.effects[1].avg, cs
    end
    local function near(a, b) return type(a) == "number" and math.abs(a - b) < 1e-6 end
    local function wield(itemId)
        __INVENTORY[16] = itemId
        __FireEvent("UNIT_INVENTORY_CHANGED", "player")
        settle()
    end
    local function setLevel(level)
        __PLAYER_LEVEL = level
        __FireEvent("PLAYER_LEVEL_UP", level)
        settle()
    end
    local function setSpellPower(sp)
        __SPELL_POWER = sp
        __FireEvent("SPELL_POWER_CHANGED")
        settle()
    end
    local function data(id) return A.spellInfo[id] and A.spellInfo[id].effects[1] end
    __WEAPONS[90001] = { subclass = Enum.ItemWeaponSubclass.Mace2H, low = 5, high = 9, speed = 2.9 }
    __WEAPONS[90002] = { subclass = Enum.ItemWeaponSubclass.Mace1H, low = 3, high = 7, speed = 2.6 }

    -- Level 1 without spell power, the case that showed 0
    local spBefore = __SPELL_POWER
    setLevel(1)
    setSpellPower(0)
    wield(90001)
    local low2h, err1 = avgOf(21084)
    __ACTION_SLOTS[31] = 21084
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 31)
    __TickOnUpdate(10, 0.1)
    local barText = abv:GetSlotText(31)
    wield(90002)
    local low1h, err2 = avgOf(21084)
    emit(("seals: level 1, no spell power: Seal of Righteousness rank 1 %s with a 2.90 two-hander (bar %s), %s with a 2.60 one-hander")
        :format(low2h and ("%.2f"):format(low2h) or tostring(err1), tostring(barText), low1h and ("%.2f"):format(low1h) or tostring(err2)))
    if not near(low2h, 108 / 100 * 1.2 * 2.9) then emit("FAIL Seal of Righteousness rank 1 with a two-hander: " .. tostring(low2h or err1)) end
    if not near(low1h, 108 / 100 * 0.85 * 2.6) then emit("FAIL Seal of Righteousness rank 1 with a one-hander: " .. tostring(low1h or err2)) end
    if barText ~= "4" then emit("FAIL Seal of Righteousness bar value at level 1 is " .. tostring(barText) .. ", expected 4") end

    -- Level 60 with 400 spell power: rank 8 has base points 1786 + 2 levels * 47
    setLevel(60)
    setSpellPower(400)
    local sor1h = avgOf(20293)
    local sof1h = avgOf(1311649)
    wield(90001)
    local sor2h = avgOf(20293)
    local sof2h = avgOf(1311649)
    local socStatus, soc = checkSpell(20375)
    local sofData, socData = data(1311649), data(20375)
    local sofExpected = sofData and sofData.valueBase + sofData.coef * 400 or -1
    local socMin = socData and socData.weaponCoef * 100 + socData.coef * 400 or -1 -- UnitDamage gives 100-150
    local socMax = socData and socData.weaponCoef * 150 + socData.coef * 400 or -1
    emit(("seals: level 60, 400 spell power: Seal of Righteousness rank 8 %.2f (one-hander) / %.2f (two-hander), Seal of Fury rank 1 %.2f / %.2f, Seal of Command rank 1 %s")
        :format(sor1h or -1, sor2h or -1, sof1h or -1, sof2h or -1,
            socStatus == "ok" and ("%.1f-%.1f"):format(soc.effects[1].min, soc.effects[1].max) or socStatus))
    if not near(sor1h, 18.8 * 0.85 * 2.6 + 0.0765 * 400) then emit("FAIL Seal of Righteousness rank 8 with a one-hander: " .. tostring(sor1h)) end
    if not near(sor2h, 18.8 * 1.2 * 2.9 + 0.12 * 400) then emit("FAIL Seal of Righteousness rank 8 with a two-hander: " .. tostring(sor2h)) end
    if sofExpected ~= 5 + 0.08200000226 * 400 or not near(sof1h, sofExpected) or not near(sof2h, sofExpected) then
        emit(("FAIL Seal of Fury rank 1: %s / %s, expected %s"):format(tostring(sof1h), tostring(sof2h), tostring(sofExpected)))
    end
    if socStatus ~= "ok" or not near(soc.effects[1].min, socMin) or not near(soc.effects[1].max, socMax) then
        emit("FAIL Seal of Command doesn't add its spell power bonus to 70% of a weapon hit")
    end

    -- Improved Seals (15% at 5/5) reaches the procs that deal the damage
    __TALENT_TREE[1] = { spellId = 20224, maxRanks = 5 }
    __TALENT_RANKS[20224] = 5
    __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
    settle()
    local sorTalent, sofTalent = avgOf(20293), avgOf(1311649)
    __TALENT_TREE[1], __TALENT_RANKS[20224] = nil, nil
    __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
    settle()
    emit(("seals: Improved Seals 5/5: Seal of Righteousness x%.3f, Seal of Fury x%.3f"):format((sorTalent or 0) / (sor2h or 1), (sofTalent or 0) / (sof2h or 1)))
    if not near(sorTalent, (sor2h or 0) * 1.15) or not near(sofTalent, (sof2h or 0) * 1.15) then
        emit("FAIL Improved Seals doesn't apply to Seal of Righteousness and Seal of Fury")
    end

    -- Seal of Fury up: Judgement is Judgement of Fury
    __AURAS.player = { { name = __SPELL_NAMES[1311649], spellId = 1311649, applications = 1, sourceUnit = "player",
        auraInstanceID = 901, duration = 30, expirationTime = 0, isHelpful = true } }
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    local judged = A.judgementSpell
    local judgement = avgOf(A.CONST.JUDGEMENT_ID)
    local jof = A.spellInfo[1311650]
    local jofExpected = -1
    if jof then
        local e = jof.effects[1]
        -- rank 1 at level 60 is an outleveled rank: it keeps a share of its spell power bonus
        local share = math.max(0.1, math.min(1, (32 + jof.maxLevel - 60) / 20))
        jofExpected = e.valueBase + e.valueRange / 2 + (math.min(60, jof.maxLevel) - jof.spellLevel) * e.valuePerLevel + e.coef * share * 400
    end
    __AURAS.player = {}
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    emit(("seals: Judgement with Seal of Fury up is spell %s, %s on average"):format(tostring(judged), judgement and ("%.1f"):format(judgement) or "nothing"))
    if judged ~= 1311650 or not near(judgement, jofExpected) then emit("FAIL Judgement with Seal of Fury up isn't Judgement of Fury rank 1") end

    -- Back to unarmed at level 60 with the old spell power: the numbers from before
    wield(nil)
    setSpellPower(spBefore)
    __ACTION_SLOTS[31] = nil
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    local differ, examples = 0, {}
    for id, v in pairs(runAll("seals checked")) do
        if base[id] and math.abs(base[id] - v) > 1e-6 then
            differ = differ + 1
            if #examples < 4 then examples[#examples + 1] = ("%s %.2f -> %.2f"):format(name(id), base[id], v) end
        end
    end
    if differ > 0 then emit(("FAIL %d spells differ after the seal checks: %s"):format(differ, table.concat(examples, ", "))) end
end

-- Channelled area spells (Hurricane, Blizzard, Rain of Fire): the cast spell only creates an area trigger on Forever;
-- the generator takes the damage from the spell its tooltip names. One tick per period of the channel.
do
    local AREA_CHANNELS = {
        DRUID = { id = 17402, name = "Hurricane", ticks = 10, base = 132 },
        MAGE = { id = 10187, name = "Blizzard", ticks = 8, base = 146 },
        WARLOCK = { id = 11678, name = "Rain of Fire", ticks = 4, base = 220 },
    }
    local want = AREA_CHANNELS[__CLASS]
    if want then
        local info = A.spellInfo[want.id]
        local status, cs = checkSpell(want.id)
        if not info or status ~= "ok" then
            emit(("FAIL %s [%d] is not calculated: %s"):format(want.name, want.id, info and status or "no data"))
        else
            local data, e = info.effects[1], cs.effects[1]
            local expected = data.valueBase + (math.min(60, info.maxLevel) - info.spellLevel) * (data.valuePerLevel or 0) + data.coef * 400
            emit(("area channel: %s %.1f x %s ticks"):format(name(want.id), e.avg, tostring(e.ticks)))
            if data.valueBase ~= want.base or e.ticks ~= want.ticks or math.abs(e.avg - expected) > 1e-6 or not info.isChannel then
                emit(("FAIL %s: %s x %s ticks, expected %s x %d (base %d)"):format(want.name, tostring(e.avg), tostring(e.ticks), tostring(expected), want.ticks, want.base))
            end
        end
    end
end

-- Druid. The stub reports 400 spell power for every school, physical included: feral abilities must not use it.
-- Claw is (weapon + 115) * 140%, Ferocious Bite gets 3% of attack power per combo point (5 assumed), Lacerate adds
-- 10% weapon damage per application already on the target (5 assumed) to its bleed, Swiftmend heals for all ticks
-- of the highest Rejuvenation or Regrowth.
if __CLASS == "DRUID" then
    local function fx(id, n)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { }, status end
        return cs.effects[n or 1] or { }, cs
    end
    local function near(a, b) return type(a) == "number" and math.abs(a - b) < 1e-4 end
    local claw, swipe, maul, bite = fx(9850), fx(9908), fx(9881), fx(31018)
    emit(("feral: Claw %s-%s, Swipe %s, Maul %s-%s, Ferocious Bite %s (%s of attack power)"):format(tostring(claw.min), tostring(claw.max),
        tostring(swipe.avg), tostring(maul.min), tostring(maul.max), tostring(bite.avg), tostring(bite.effectiveApCoef)))
    if not near(claw.min, (100 + 115) * 1.4) or not near(claw.max, (150 + 115) * 1.4) then emit("FAIL Claw rank 5 is not (weapon + 115) * 140%") end
    if not near(swipe.avg, 83) then emit("FAIL Swipe rank 5 is not 83") end
    if not near(maul.min, 100 + 128) or not near(maul.max, 150 + 128) then emit("FAIL Maul rank 7 is not weapon + 128") end
    if not near(bite.avg, 102 + 5 * 181 + 0.03 * 5 * 900) then emit("FAIL Ferocious Bite rank 6 is not 102 + 181 and 3% of attack power per combo point") end
    local withCoef, example = 0, nil
    for _, id in ipairs(spellIds) do
        local info = A.spellInfo[id]
        if info.schoolMask == 1 then
            for _, e in ipairs(info.effects) do
                if (e.coef or 0) ~= 0 then withCoef, example = withCoef + 1, example or name(id) end
            end
        end
    end
    if withCoef > 0 then emit(("FAIL %d physical spell effects have a spell power coefficient, %s for one"):format(withCoef, example)) end

    local hit, lacerate = fx(1235827, 1)
    local bleed = fx(1235827, 2)
    emit(("Lacerate: %s-%s weapon damage on 5 applications, bleed %s x %s"):format(tostring(hit.min), tostring(hit.max), tostring(bleed.avg), tostring(bleed.ticks)))
    -- 20% weapon damage per application (the client's hotfix; the table export had 10%)
    if not near(hit.min, 1.0 * 100) or not near(hit.max, 1.0 * 150) then emit("FAIL Lacerate rank 5 is not 100% weapon damage with 5 applications") end
    if not near(bleed.avg, 15) or bleed.ticks ~= 5 or type(lacerate) ~= "table" or not bleed.auraStack then emit("FAIL Lacerate rank 5 bleed is not 15 x 5 with stacks") end
    -- 95% to hit, 5% dodged; a bleed ignores armor
    if not near(bleed.avgAfterMitigation, 15 * 5 * 0.90) then emit("FAIL Lacerate bleed is reduced by armor: " .. tostring(bleed.avgAfterMitigation)) end
    -- Sustained 5 stacks: a cast before the last tick keeps them (4 ticks of 5 x 15), and it misses or is dodged like
    -- the bleed
    local stack = bleed.auraStack or {}
    emit(("Lacerate: sustained %s stacks %s x %s, %s after misses and dodges"):format(tostring(stack.stacks), tostring(stack.avg), tostring(stack.ticks), tostring(stack.avgAfterMitigation)))
    if stack.stacks ~= 5 or stack.ticks ~= 4 or not near(stack.avgAfterMitigation, 4 * 15 * 5 * 0.90) then
        emit("FAIL Lacerate's sustained 5 stacks are not 4 ticks of 5 x 15 with 10% missed or dodged")
    end

    local rejuv, regrowthHot, swiftmend = fx(25299), fx(9858, 2), fx(18562)
    local rejuvTotal, regrowthTotal = (rejuv.avg or 0) * (rejuv.ticks or 0), (regrowthHot.avg or 0) * (regrowthHot.ticks or 0)
    local parts = {}
    for _, c in ipairs(swiftmend.consumed or {}) do parts[#parts + 1] = ("%s %.0f"):format(c.name, c.value) end
    emit(("Swiftmend: %s-%s (%s)"):format(tostring(swiftmend.min), tostring(swiftmend.max), table.concat(parts, ", ")))
    if rejuvTotal <= 0 or regrowthTotal <= 0 or #parts ~= 2
        or not near(swiftmend.min, math.min(rejuvTotal, regrowthTotal)) or not near(swiftmend.max, math.max(rejuvTotal, regrowthTotal)) then
        emit(("FAIL Swiftmend is %s-%s, Rejuvenation heals %s and Regrowth %s over their duration"):format(tostring(swiftmend.min), tostring(swiftmend.max), tostring(rejuvTotal), tostring(regrowthTotal)))
    end
    tooltipFor(18562)
    local lines = table.concat(GameTooltip.__lines, " / ")
    if not lines:find(__SPELL_NAMES[25299], 1, true) or not lines:find(__SPELL_NAMES[9858], 1, true) then emit("FAIL Swiftmend's tooltip doesn't name Rejuvenation and Regrowth") end

    -- Bleeds ignore armor, so their tooltips have no armor line: Rip, Pounce and Pounce Bleed. Claw and Rake's
    -- direct hit keep it.
    do
        local withArmor = {}
        for _, id in ipairs({ 1079, 9005, 9007, 1082, 1822 }) do
            tooltipFor(id)
            withArmor[id] = table.concat(GameTooltip.__lines, " / "):find("Avg. resisted", 1, true) ~= nil
        end
        emit(("druid armor lines: Rip %s, Pounce %s, Pounce Bleed %s, Claw %s, Rake %s"):format(tostring(withArmor[1079]),
            tostring(withArmor[9005]), tostring(withArmor[9007]), tostring(withArmor[1082]), tostring(withArmor[1822])))
        if withArmor[1079] or withArmor[9005] or withArmor[9007] then emit("FAIL a bleed's tooltip shows an armor reduction its numbers don't apply") end
        if not withArmor[1082] or not withArmor[1822] then emit("FAIL Claw or Rake has no armor line") end
    end

    -- The target's healing taken counts once: Mortal Strike halves the periodic heals and Swiftmend alike; Amplify
    -- Magic's healing taken adds nothing to Swiftmend, which has no healing power coefficient of its own.
    local function assume(spellId, stacks)
        SpellCalc_settings.assumedTargetAuras[spellId] = stacks
        A:UpdateAssumedTargetAuras()
        settle()
    end
    local function swiftmendAndHots()
        local r, g = fx(25299), fx(9858, 2)
        local rejuvSum, regrowthSum = (r.avg or 0) * (r.ticks or 0), (g.avg or 0) * (g.ticks or 0)
        local s = fx(18562)
        return rejuvSum, regrowthSum, s.min, s.max
    end
    assume(27580, 1)
    local rejuvMs, regrowthMs, swiftMinMs, swiftMaxMs = swiftmendAndHots()
    assume(27580, nil)
    assume(10170, 1)
    local _, _, swiftMinAmp, swiftMaxAmp = swiftmendAndHots()
    -- So Swiftmend doesn't list Amplify Magic's healing taken among its buffs; Rejuvenation does.
    local function lists(id, names)
        local _, cs = fx(id)
        for _, b in ipairs(type(cs) == "table" and cs.buffs or {}) do
            for _, n in ipairs(names) do if b == n then return true end end
        end
        return false
    end
    local healTaken = {}
    for i, n in ipairs(A.stats.targetModHealPower.buffs) do healTaken[i] = n end
    local swiftListsAmp, rejuvListsAmp = lists(18562, healTaken), lists(25299, healTaken)
    assume(10170, nil)
    emit(("Swiftmend lists Amplify Magic's healing taken: %s (Rejuvenation: %s)"):format(tostring(swiftListsAmp), tostring(rejuvListsAmp)))
    if #healTaken == 0 or swiftListsAmp or not rejuvListsAmp then emit("FAIL Swiftmend lists Amplify Magic's healing taken, which adds nothing to it") end
    emit(("Swiftmend: %s-%s with Mortal Strike on the target (Rejuvenation %s, Regrowth %s), %s-%s with Amplify Magic"):format(
        tostring(swiftMinMs), tostring(swiftMaxMs), tostring(rejuvMs), tostring(regrowthMs), tostring(swiftMinAmp), tostring(swiftMaxAmp)))
    if not near(rejuvMs, rejuvTotal * 0.5) or not near(swiftMinMs, math.min(rejuvMs, regrowthMs)) or not near(swiftMaxMs, math.max(rejuvMs, regrowthMs)) then
        emit("FAIL Mortal Strike on the target doesn't halve Swiftmend once, like the heals it consumes")
    end
    if not near(swiftMinAmp, math.min(rejuvTotal, regrowthTotal)) or not near(swiftMaxAmp, math.max(rejuvTotal, regrowthTotal)) then
        emit("FAIL Amplify Magic on the target adds to Swiftmend through the periodic heal it consumes")
    end
    -- At level 24 without healing power, Wound Poison x5 with Dampen Magic takes the tick of Rejuvenation rank 4
    -- (the highest rank then, which Swiftmend consumes) below 0, where it stops. Their flat healing taken still
    -- adds nothing to Swiftmend: it heals as on a target without them.
    do
        local healingBefore, levelBefore = __SPELL_HEALING, __PLAYER_LEVEL
        local function setState(healing, level)
            __SPELL_HEALING, __PLAYER_LEVEL = healing, level
            __FireEvent("PLAYER_LEVEL_UP", level)
            __FireEvent("SPELL_POWER_CHANGED")
            settle()
        end
        local function lowSwiftmend()
            local r, s = fx(2090), fx(18562)
            return r.avg, s.min, s.max, r.ticks
        end
        -- The stub knows every rank: only those a level 24 druid can have learned for this check
        local isPlayerSpell, isSpellKnown = IsPlayerSpell, IsSpellKnown
        IsPlayerSpell = function(id) return A.spellInfo[id] ~= nil and A.spellInfo[id].spellLevel <= 24 end
        IsSpellKnown = IsPlayerSpell
        setState(0, 24)
        local rejuvBare, swiftMinBare, swiftMaxBare, rejuvTicks = lowSwiftmend()
        assume(13224, 5)
        assume(10174, 1)
        local rejuvCut, swiftMinCut, swiftMaxCut = lowSwiftmend()
        assume(13224, nil)
        assume(10174, nil)
        IsPlayerSpell, IsSpellKnown = isPlayerSpell, isSpellKnown
        setState(healingBefore, levelBefore)
        if not rejuvBare or not near(swiftMaxBare, rejuvBare * (rejuvTicks or 0)) then
            emit("FAIL Swiftmend at level 24 doesn't consume Rejuvenation rank 4")
        end
        emit(("Swiftmend at level 24 without healing power: %s-%s, %s-%s with Wound Poison x5 and Dampen Magic on the target (a Rejuvenation rank 4 tick %s, %s with them)"):format(
            tostring(swiftMinBare), tostring(swiftMaxBare), tostring(swiftMinCut), tostring(swiftMaxCut), tostring(rejuvBare), tostring(rejuvCut)))
        if not rejuvBare or rejuvBare <= 0 or rejuvCut ~= 0 then emit("FAIL Wound Poison x5 and Dampen Magic don't take a Rejuvenation rank 4 tick to 0 without healing power") end
        if not swiftMinBare or swiftMinBare <= 0 or not near(swiftMinCut, swiftMinBare) or not near(swiftMaxCut, swiftMaxBare) then
            emit("FAIL the target's flat healing taken changes Swiftmend once it takes the periodic heal to 0")
        end
        local _, _, swiftMinBack, swiftMaxBack = swiftmendAndHots()
        if not near(swiftMinBack, math.min(rejuvTotal, regrowthTotal)) or not near(swiftMaxBack, math.max(rejuvTotal, regrowthTotal)) then
            emit("FAIL Swiftmend isn't back after the healing power and the target's auras are")
        end
    end

    -- Armor reductions (Sunder Armor x5 and Expose Armor on a level 60 mob, Faerie Fire on a player target with no
    -- armor known) can't take the armor below 0: no mitigation, never more damage than unmitigated.
    local function armorOf()
        local e, cs = fx(9850)
        if type(cs) ~= "table" then return { } end
        return { armor = cs.resistance, mitigation = cs.avgResist, after = e.avgAfterMitigation }
    end
    local clawMob = armorOf()
    assume(11597, 5)
    assume(11198, 1)
    local clawStripped = armorOf()
    assume(11597, nil)
    assume(11198, nil)
    __TARGET = { name = "Enemy", level = 60, creatureType = { "Humanoid", 7 }, class = "WARRIOR", isPlayer = true }
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local clawPlayer = armorOf()
    assume(9907, 1)
    local clawPlayerFF = armorOf()
    assume(11597, 5)
    assume(11198, 1)
    assume(1225841, 1)
    local clawPlayerAll = armorOf()
    assume(9907, nil)
    assume(11597, nil)
    assume(11198, nil)
    assume(1225841, nil)
    __TARGET = nil
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    emit(("Claw: armor %s (%s after), %s with Sunder Armor x5 and Expose Armor (%s after); player target %s, %s with Faerie Fire, %s with all four"):format(
        tostring(clawMob.armor), tostring(clawMob.after), tostring(clawStripped.armor), tostring(clawStripped.after),
        tostring(clawPlayer.after), tostring(clawPlayerFF.after), tostring(clawPlayerAll.after)))
    if not (clawMob.mitigation and clawMob.mitigation > 0) or clawStripped.armor ~= 0 or clawStripped.mitigation ~= 0 or clawPlayerFF.armor ~= 0
        or clawPlayerFF.mitigation ~= 0 or clawPlayerAll.mitigation ~= 0 or not near(clawPlayerFF.after, clawPlayer.after) or not near(clawPlayerAll.after, clawPlayer.after) then
        emit("FAIL armor reductions take the target's armor below 0")
    end

    -- The one-roll attack table: hit beyond the miss chance leaves the whole table to dodge, parry, glancing and
    -- block. An auto attack from the front against a level 63 mob with 30% hit (29% after the level penalty):
    -- 6.5% dodged, 14% parried, 40% glancing and 5% blocked all fit.
    local fromFront, hitBonus = SpellCalc_settings.meleeFromFront, A.stats.hitBonus.val
    SpellCalc_settings.meleeFromFront = true
    A.stats.hitBonus.val = 30
    __TARGET = { name = "Elite", level = 63, creatureType = { "Humanoid", 7 }, class = "WARRIOR", isPlayer = false }
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local _, clawCs = fx(9850)
    local tableCalc = A.MeleeCalc:New()
    tableCalc:Init(clawCs, false, true, false, false)
    local tableHit, dodge, parry, glancing, block, tableBonus = tableCalc:GetMDPGB()
    SpellCalc_settings.meleeFromFront = fromFront
    A.stats.hitBonus.val = hitBonus
    __TARGET = nil
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local realMiss = math.max(0, 100 - tableHit - tableBonus)
    emit(("attack table, level 63 from the front, 30%% hit: miss %s, dodge %s, parry %s, glancing %s, block %s"):format(
        tostring(realMiss), tostring(dodge), tostring(parry), tostring(glancing), tostring(block)))
    if realMiss ~= 0 or block ~= 5 or not (dodge > 0 and parry > 0 and glancing > 0) or realMiss + dodge + parry + glancing + block > 100 then
        emit("FAIL hit beyond the miss chance shrinks the room for dodge, parry, glancing and block in the attack table")
    end

    -- A triggered spell with a direct and a periodic part (none in the data yet) is cast with its parent: the ticks it
    -- gets in while the next one is cast come from the parent's cast time in seconds. A test spell that triggers
    -- Regrowth and is cast like it gets as many as Regrowth itself.
    local TRIGGER = 99999904
    A.spellInfo[TRIGGER] = { spellLevel = 1, maxLevel = 0, school = 4, schoolMask = 8, defType = 1, effects = { { valueBase = 0, valueRange = 0,
        coef = 0, coefAP = 0, effectType = A.CONST.SPELL_EFFECT_TYPES.SPELL_EFFECT_TRIGGER_SPELL, triggeredSpell = 9858 } } }
    __SPELL_NAMES[TRIGGER] = "Regrowth Trigger"
    local _, regrowthCs = fx(9858)
    local regrowthTicks = type(regrowthCs) == "table" and regrowthCs.combined and regrowthCs.combined.spam.ticksUsed
    local triggerStatus, triggerCs = checkSpell(TRIGGER)
    local triggered = triggerStatus == "ok" and triggerCs.effects[1].spellData
    local triggeredTicks = triggered and triggered.combined and triggered.combined.spam.ticksUsed or tostring(triggerCs):gsub("\n.*", "")
    A.spellInfo[TRIGGER], __SPELL_NAMES[TRIGGER] = nil, nil
    emit(("triggered Regrowth: %s ticks while the next one is cast, Regrowth %s"):format(tostring(triggeredTicks), tostring(regrowthTicks)))
    if not regrowthTicks or triggeredTicks ~= regrowthTicks then emit("FAIL a triggered spell counts its ticks during the next cast from another cast time") end

    if A.spellInfo[22845] then emit("FAIL Frenzied Regeneration's empty heal [22845] is in the data") end
    -- Savage Roar (407988) is a Season of Discovery rune no druid can get on Forever; its +30% physical damage
    -- would apply in every form
    if A.aurasPlayer[407988] then emit("FAIL the Season of Discovery Savage Roar buff [407988] is in the aura data") end

    -- Buffs that restore a power or let mana regenerate while casting. Only mana counts: Enrage's rage is no mp5,
    -- of Revitalization's mana, energy and rage only the 1250 mp5. Dreamstate and Innervate let 50% and 100% of the
    -- regeneration continue while casting.
    local function withBuff(spellId, read)
        __AURAS.player = { { name = __SPELL_NAMES[spellId] or ("spell " .. spellId), spellId = spellId, applications = 1, sourceUnit = "player",
            auraInstanceID = 904, duration = 10, expirationTime = 0, isHelpful = true } }
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        settle()
        local a, b = read()
        __AURAS.player = {}
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        settle()
        return a, b
    end
    local function regrowthCost() local _, cs = fx(9858); return type(cs) == "table" and cs.effectiveCost or nil end
    local mp5, casting, regen, cost = A.stats.mp5.val, A.stats.manaRegCasting, A.stats.manaRegBase, regrowthCost()
    local mp5Enrage, costEnrage = withBuff(5229, function() return A.stats.mp5.val, regrowthCost() end)
    local mp5Revitalization = withBuff(1290042, function() return A.stats.mp5.val end)
    local castingDreamstate = withBuff(408261, function() return A.stats.manaRegCasting end)
    local castingInnervate = withBuff(29166, function() return A.stats.manaRegCasting end)
    emit(("druid: mp5 %s, %s with Enrage, %s with Revitalization; regeneration while casting %s, %s with Dreamstate, %s with Innervate"):format(
        tostring(mp5), tostring(mp5Enrage), tostring(mp5Revitalization), tostring(casting), tostring(castingDreamstate), tostring(castingInnervate)))
    if mp5Enrage ~= mp5 or not near(costEnrage, cost) then emit("FAIL Enrage's rage counts as mana regeneration") end
    if not near(mp5Revitalization, mp5 + 1250) then emit("FAIL Revitalization doesn't give exactly its 1250 mp5 of mana") end
    if regen <= 0 or not near(castingDreamstate, casting + 0.5 * regen) or not near(castingInnervate, casting + regen) then
        emit("FAIL Dreamstate and Innervate don't let 50% and 100% of the mana regeneration continue while casting")
    end
    if A.stats.mp5.val ~= mp5 or not near(A.stats.manaRegCasting, casting) then emit("FAIL the regeneration isn't back after the buffs are gone") end

    -- Innervate's mana and the "assume Innervate" mana pool count against the regeneration while casting the druid
    -- has without Innervate: the same while its buff is up, though the buff adds to that regeneration.
    local function innervate()
        local status, cs = checkSpell(29166)
        return status == "ok" and cs.effects[1].avg or nil, A:GetEffectiveManaPool()
    end
    SpellCalc_settings.calcEffManaInnervate = true
    local innervateTick, innervatePool = innervate()
    local innervateTickBuffed, innervatePoolBuffed = withBuff(29166, innervate)
    SpellCalc_settings.calcEffManaInnervate = false
    emit(("druid: Innervate %s mana per tick, %s with its buff up; assumed Innervate's mana pool %s, %s with the buff up"):format(
        tostring(innervateTick), tostring(innervateTickBuffed), tostring(innervatePool), tostring(innervatePoolBuffed)))
    if not innervateTick or innervateTick <= 0 or not near(innervateTickBuffed, innervateTick) or not near(innervatePoolBuffed, innervatePool) then
        emit("FAIL Innervate's own buff counts against the mana Innervate gives")
    end

    -- Dreamstate (50%) and Innervate (100%) together: no more than all of the regeneration continues while casting,
    -- and Innervate's mana still counts against the 50% the druid has without Innervate.
    local function withBuffs(spellIds, read)
        __AURAS.player = {}
        for n, spellId in ipairs(spellIds) do
            __AURAS.player[n] = { name = __SPELL_NAMES[spellId] or ("spell " .. spellId), spellId = spellId, applications = 1,
                sourceUnit = "player", auraInstanceID = 903 + n, duration = 10, expirationTime = 0, isHelpful = true }
        end
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        settle()
        local a, b = read()
        __AURAS.player = {}
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        settle()
        return a, b
    end
    local function tickAndCasting() return (innervate()), A.stats.manaRegCasting end
    local tickDreamstate = withBuffs({ 408261 }, tickAndCasting)
    local tickBoth, castingBoth = withBuffs({ 408261, 29166 }, tickAndCasting)
    emit(("druid: regeneration while casting %s of %s with Dreamstate and Innervate; Innervate %s mana per tick with Dreamstate, %s with both"):format(
        tostring(castingBoth), tostring(regen), tostring(tickDreamstate), tostring(tickBoth)))
    if not near(castingBoth, regen) then emit("FAIL Dreamstate and Innervate together let more than all of the regeneration continue while casting") end
    if not tickDreamstate or not near(tickBoth, tickDreamstate) or near(tickDreamstate, innervateTick) then
        emit("FAIL with Dreamstate and Innervate up, Innervate's mana doesn't count against Dreamstate's 50% alone")
    end
    if not near(A.stats.manaRegCasting, casting) then emit("FAIL the regeneration while casting isn't back after Dreamstate and Innervate") end
end

-- Mage. Arcane Wrath gains 5% of maximum mana as spell power; Flamestrike burns for 4 more ticks (an area trigger
-- on Forever, the tick is the spell its tooltip names); Frost Ward and Ice Barrier absorb 10% of spell power more,
-- and Frost Warding 10% more per rank of all of it; Mana Shield drains 2 mana per point absorbed, less with Arcane
-- Shielding; Mage Armor keeps 50% of the regeneration while casting. A frozen target (assumed in the settings):
-- Ice Lance deals 300% more, Shatter adds its critical strike chance. Winter's Chill (assumed, 5 applications):
-- Cone of Cold takes 20% more damage and 7% of spell power more per application.
if __CLASS == "MAGE" then
    -- A copy of the numbers: the addon recalculates a spell in place, so the tables themselves change later.
    local function fx(id, n)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { } end
        local e = cs.effects[n or 1] or { }
        return { avg = e.avg, min = e.min, max = e.max, ticks = e.ticks, spellPower = e.spellPower,
            crit = cs.critChance, cost = cs.effectiveCost, baseCost = cs.baseCost }
    end
    local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-4 end
    local function baseOf(id, n)
        local info = A.spellInfo[id]
        local e = info and info.effects[n or 1]
        if not e then return nil, { } end
        return e.valueBase + e.valueRange / 2 + (math.min(60, info.maxLevel) - info.spellLevel) * (e.valuePerLevel or 0), e
    end
    local function talents(ranks)
        for i = #__TALENT_TREE, 1, -1 do
            __TALENT_RANKS[__TALENT_TREE[i].spellId] = nil
            __TALENT_TREE[i] = nil
        end
        for spellId, rank in pairs(ranks) do
            __TALENT_TREE[#__TALENT_TREE + 1] = { spellId = spellId, maxRanks = rank }
            __TALENT_RANKS[spellId] = rank
        end
        __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
        settle()
    end
    local function assume(spellId, stacks)
        SpellCalc_settings.assumedTargetAuras[spellId] = stacks
        A:UpdateAssumedTargetAuras()
        settle()
    end
    local WRATH, FLAMESTRIKE, FROST_WARD, ICE_BARRIER, MANA_SHIELD = 1326082, 10216, 28609, 13033, 10193
    local ICE_LANCE, FROSTBOLT, CONE_OF_COLD, FROST_NOVA, WINTERS_CHILL = 1240047, 25304, 10161, 10230, 12579

    local maxMana = A.stats.manaMax
    local wrath = fx(WRATH)
    local wrathBase, wrathData = baseOf(WRATH)
    emit(("mage: Arcane Wrath %s with %s spell power (400 + 5%% of %s mana)"):format(tostring(wrath.avg), tostring(wrath.spellPower), tostring(maxMana)))
    if wrathData.spellPowerPctOfMana ~= 5 or maxMana <= 0 or not near(wrath.spellPower, 400 + 0.05 * maxMana)
        or not near(wrath.avg, wrathBase + (400 + 0.05 * maxMana) * wrathData.coef) then
        emit("FAIL Arcane Wrath doesn't gain 5% of maximum mana as spell power")
    end

    local burn = fx(FLAMESTRIKE, 2)
    local burnBase, burnData = baseOf(FLAMESTRIKE, 2)
    emit(("mage: Flamestrike burns for %s x %s"):format(tostring(burn.avg), tostring(burn.ticks)))
    if burnBase ~= 83 or burn.ticks ~= 4 or not near(burn.avg, 83 + (burnData.coef or 0) * 400) or (burnData.coef or 0) <= 0 then
        emit("FAIL Flamestrike rank 6 has no burn of 83 plus spell power every 2 s for 8 s")
    end

    local ward, barrier = fx(FROST_WARD), fx(ICE_BARRIER)
    local wardBase, barrierBase = baseOf(FROST_WARD), baseOf(ICE_BARRIER)
    local shield = fx(MANA_SHIELD)
    emit(("mage: Frost Ward %s, Ice Barrier %s, Mana Shield costs %s for %s absorbed"):format(tostring(ward.avg), tostring(barrier.avg),
        tostring(shield.cost), tostring(shield.avg)))
    if not near(ward.avg, wardBase + 0.1 * 400) then emit("FAIL Frost Ward doesn't absorb 10% of spell power on top of its base") end
    if not near(barrier.avg, barrierBase + 0.1 * 400) then emit("FAIL Ice Barrier doesn't absorb 10% of spell power on top of its base") end
    if not shield.avg or not near(shield.cost, shield.baseCost + 2 * shield.avg) then
        emit("FAIL Mana Shield doesn't drain 2 mana per point absorbed")
    end

    -- Regeneration while casting beyond Mana Shield's own cost makes up for part of its drain: the cost stops at 0
    -- only after the drain is added.
    do
        local manaRegen = GetManaRegen
        GetManaRegen = function() return 125, 125 end
        A:UpdateManaRegen()
        settle()
        local surplus = fx(MANA_SHIELD)
        local status, cs = checkSpell(MANA_SHIELD)
        local castTime = status == "ok" and math.min(5, cs.effCastTime) or 0
        local regen = castTime * (math.max(A.stats.mp5.val / 5, A.stats.manaRegAura) + A.stats.manaRegCasting)
        -- The casts and the time until out of mana follow that cost too
        local surplusCasts = status == "ok" and cs.castingData.castsToOom
        local surplusTime, surplusCastTime = status == "ok" and cs.castingData.timeToOom, status == "ok" and cs.effCastTime
        GetManaRegen = manaRegen
        A:UpdateManaRegen()
        settle()
        emit(("mage: Mana Shield costs %s for %s absorbed with %s mana regenerated while it is cast"):format(tostring(surplus.cost),
            tostring(surplus.avg), tostring(regen)))
        if not surplus.avg or not (regen > surplus.baseCost) or not near(surplus.cost, surplus.baseCost - regen + 2 * surplus.avg) then
            emit("FAIL regeneration beyond Mana Shield's cost doesn't make up for part of its drain")
        end

        -- Mana Shield's casts and time until out of mana come from its cost with the drain, the casts rounded down
        -- with "real" casts until out of mana chosen.
        local function toOom()
            local s, c = checkSpell(MANA_SHIELD)
            if s ~= "ok" then return end
            return c.castingData.castsToOom, c.castingData.timeToOom, c.effCastTime, c.effectiveCost
        end
        local casts, oomTime, shieldCastTime, shieldCost = toOom()
        SpellCalc_settings.useRealToOom = true
        A:TriggerUpdate()
        settle()
        local realCasts, realTime = toOom()
        SpellCalc_settings.useRealToOom = false
        A:TriggerUpdate()
        settle()
        emit(("mage: Mana Shield %s casts and %s s until out of mana (%s and %s s in whole casts), %s casts and %s s with the regeneration"):format(
            tostring(casts), tostring(oomTime), tostring(realCasts), tostring(realTime), tostring(surplusCasts), tostring(surplusTime)))
        if not casts or not near(casts, A:GetEffectiveManaPool() / shieldCost) or not near(oomTime, casts * shieldCastTime) then
            emit("FAIL Mana Shield's time until out of mana doesn't follow its cost with the drain")
        end
        if not casts or casts == math.floor(casts) or realCasts ~= math.floor(casts) or not near(realTime, realCasts * shieldCastTime) then
            emit("FAIL Mana Shield's casts until out of mana aren't rounded down with real casts chosen")
        end
        if not surplusCasts or surplusCasts <= 0 or not near(surplusTime, surplusCasts * surplusCastTime) then
            emit("FAIL Mana Shield's time until out of mana ignores its drain when regeneration covers its own cost")
        end
    end

    -- The spell damage the target takes (Amplify Magic +113, Dampen Magic -135) changes Frostbolt, not the mage's
    -- own absorbs, which don't list it either.
    local boltPlain = fx(FROSTBOLT)
    local takenChanges, takenListed = {}, {}
    for _, aura in ipairs({ 10170, 10174 }) do
        assume(aura, 1)
        local wardTaken, barrierTaken, boltTaken = fx(FROST_WARD), fx(ICE_BARRIER), fx(FROSTBOLT)
        local _, barrierCs = checkSpell(ICE_BARRIER)
        for _, b in ipairs(type(barrierCs) == "table" and barrierCs.buffs or {}) do
            for _, n in ipairs(A.stats.targetSchoolModSpellPower[A.CONST.SCHOOL.FROST].buffs) do
                if b == n then takenListed[#takenListed + 1] = name(aura) end
            end
        end
        if not near(wardTaken.avg, ward.avg) or not near(barrierTaken.avg, barrier.avg) or near(boltTaken.avg, boltPlain.avg) then
            takenChanges[#takenChanges + 1] = ("%s: Frost Ward %s, Ice Barrier %s, Frostbolt %s"):format(name(aura), tostring(wardTaken.avg),
                tostring(barrierTaken.avg), tostring(boltTaken.avg))
        end
        assume(aura, nil)
    end
    emit(("mage: the target's spell damage taken: %d wrong, listed on Ice Barrier by %d"):format(#takenChanges, #takenListed))
    if #takenChanges > 0 then emit("FAIL the target's spell damage taken changes the mage's absorbs or not Frostbolt: " .. table.concat(takenChanges, "; ")) end
    if #takenListed > 0 then emit("FAIL Ice Barrier lists the target's spell damage taken: " .. table.concat(takenListed, ", ")) end
    for _, id in ipairs({ 6117, 22782, 22783 }) do
        local aura = A.aurasPlayer[id]
        if not aura or aura[1].value ~= 50 then emit("FAIL Mage Armor [" .. id .. "] doesn't keep 50% of the mana regeneration while casting") end
    end

    -- Evocation's mana counts against the regeneration while casting the mage has without it: the same while its
    -- buff is up (while it is channelled), though the buff adds to that regeneration.
    local function evocationTick() local status, cs = checkSpell(12051); return status == "ok" and cs.effects[1].avg or nil end
    local evocation = evocationTick()
    __AURAS.player = { { name = __SPELL_NAMES[12051] or "Evocation", spellId = 12051, applications = 0, sourceUnit = "player",
        auraInstanceID = 906, duration = 8, expirationTime = 0, isHelpful = true } }
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    local evocationChannelled, castingChannelled = evocationTick(), A.stats.manaRegCasting
    __AURAS.player = {}
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    emit(("mage: Evocation %s mana per tick, %s while channelled (regeneration while casting %s then)"):format(tostring(evocation),
        tostring(evocationChannelled), tostring(castingChannelled)))
    if not evocation or evocation <= 0 or not near(evocationChannelled, evocation) or not (castingChannelled > A.stats.manaRegCasting) then
        emit("FAIL Evocation's own buff counts against the mana Evocation gives")
    end

    -- Frost Warding 2/2, Arcane Shielding 2/2
    talents({ [11189] = 2, [11252] = 2 })
    local wardTalent, barrierTalent = fx(FROST_WARD), fx(ICE_BARRIER)
    local shieldTalent = fx(MANA_SHIELD)
    emit(("mage: Frost Warding 2/2: Frost Ward %s, Ice Barrier %s; Arcane Shielding 2/2: Mana Shield costs %s"):format(
        tostring(wardTalent.avg), tostring(barrierTalent.avg), tostring(shieldTalent.cost)))
    if not near(wardTalent.avg, (ward.avg or 0) * 1.2) or not near(barrierTalent.avg, (barrier.avg or 0) * 1.2) then
        emit("FAIL Frost Warding 2/2 doesn't add 20% to all of Frost Ward and Ice Barrier")
    end
    if not shieldTalent.avg or not near(shieldTalent.cost, shieldTalent.baseCost + 2 * (1 - 0.33) * shieldTalent.avg) then
        emit("FAIL Arcane Shielding 2/2 doesn't reduce Mana Shield's drain by 33%")
    end

    -- Frozen target, without and with Shatter 3/3
    talents({})
    local lance, bolt = fx(ICE_LANCE), fx(FROSTBOLT)
    assume(FROST_NOVA, 1)
    local lanceFrozen, boltFrozen = fx(ICE_LANCE), fx(FROSTBOLT)
    talents({ [11170] = 3 })
    local boltShatter = fx(FROSTBOLT)
    assume(FROST_NOVA, nil)
    local boltUnfrozen = fx(FROSTBOLT)
    talents({})
    local lanceAfter = fx(ICE_LANCE)
    emit(("mage: Ice Lance %s, %s on a frozen target; Frostbolt crit %s%%, %s%% frozen with Shatter 3/3"):format(tostring(lance.avg), tostring(lanceFrozen.avg),
        tostring(bolt.crit), tostring(boltShatter.crit)))
    if not lance.avg or lance.avg <= 0 or not near(lanceFrozen.avg, lance.avg * 4) then emit("FAIL Ice Lance doesn't deal 300% more damage to a frozen target") end
    if not near(boltFrozen.crit, bolt.crit) or not near(boltFrozen.avg, bolt.avg) then emit("FAIL a frozen target changes Frostbolt without Shatter") end
    if not near(boltShatter.crit, (bolt.crit or 0) + 50) then emit("FAIL Shatter 3/3 doesn't add 50% critical strike chance against a frozen target") end
    if not near(boltUnfrozen.crit, bolt.crit) then emit("FAIL Shatter adds critical strike chance to a target that isn't frozen") end
    if not near(lanceAfter.crit, lance.crit) or not near(lanceAfter.avg, lance.avg) then
        emit("FAIL Ice Lance isn't back to normal after the frozen target is deselected")
    end
    local frozenOption
    for _, group in pairs(A.AssumedTargetAuraSettings()) do
        if type(group) == "table" and group.type == "group" and group.args["aura" .. FROST_NOVA] then frozenOption = group.args["aura" .. FROST_NOVA].name end
    end
    if type(frozenOption) ~= "string" or not frozenOption:find("Frozen target", 1, true) or not frozenOption:find(__SPELL_NAMES[FROST_NOVA], 1, true) then
        emit("FAIL the frozen target option isn't offered as \"Frozen target (Frost Nova ...)\": " .. tostring(frozenOption))
    end

    -- Fire Power 3/3 with 4 of the mage's Fire effects on the target: 12% more Fire damage, nothing for Frost
    local FIREBALL, FIRE_POWER, FIRE_WARD = 25306, 11124, 10225
    local fireball, fireballDot, fireWard = fx(FIREBALL), fx(FIREBALL, 2), fx(FIRE_WARD)
    assume(FIRE_POWER, 4)
    local fireballNoTalent = fx(FIREBALL)
    talents({ [FIRE_POWER] = 3 })
    local fireballPower, fireballDotPower, boltPower, fireWardPower = fx(FIREBALL), fx(FIREBALL, 2), fx(FROSTBOLT), fx(FIRE_WARD)
    assume(FIRE_POWER, 2)
    local fireballTwo = fx(FIREBALL)
    assume(FIRE_POWER, nil)
    local fireballNoEffects = fx(FIREBALL)
    talents({})
    emit(("mage: Fireball %s, %s with Fire Power 3/3 and 4 Fire effects on the target, %s with 2"):format(tostring(fireball.avg), tostring(fireballPower.avg), tostring(fireballTwo.avg)))
    if not fireball.avg or not near(fireballPower.avg, fireball.avg * 1.12) or not near(fireballDotPower.avg, (fireballDot.avg or 0) * 1.12)
        or not near(fireballTwo.avg, fireball.avg * 1.06) then
        emit("FAIL Fire Power 3/3 doesn't add 3% Fire damage per assumed Fire effect on the target")
    end
    if not near(fireballNoTalent.avg, fireball.avg) or not near(fireballNoEffects.avg, fireball.avg) then
        emit("FAIL Fire Power changes Fireball without the talent or without Fire effects on the target")
    end
    if not near(boltPower.avg, bolt.avg) or not near(fireWardPower.avg, fireWard.avg) then emit("FAIL Fire Power changes Frostbolt or Fire Ward") end

    -- Winter's Chill, 5 applications
    local cone = fx(CONE_OF_COLD)
    local coneBase, coneData = baseOf(CONE_OF_COLD)
    assume(WINTERS_CHILL, 5)
    local coneChilled = fx(CONE_OF_COLD)
    assume(WINTERS_CHILL, nil)
    emit(("mage: Cone of Cold %s, %s with 5 applications of Winter's Chill"):format(tostring(cone.avg), tostring(coneChilled.avg)))
    if not near(cone.avg, coneBase + coneData.coef * 400) or not near(coneChilled.avg, (coneBase + (coneData.coef + 5 * 0.07) * 400) * 2) then
        emit("FAIL Winter's Chill x5 doesn't double Cone of Cold and add 35% of spell power")
    end

    -- Ignite 5/5: "critical strikes from Fire damage spells" burn for 40% more. Forever's class mask bits are
    -- shared (Frostbolt and Arcane Blast have Fireball's bit, Ice Lance Fire Blast's): Frost and Arcane spells get
    -- nothing, Frostfire Bolt (Fire and Frost) does.
    local function critExtra(id)
        local status, cs = checkSpell(id)
        return status == "ok" and cs.effects[1].critExtraAvg or nil
    end
    talents({ [11119] = 5 })
    local igniteFire, igniteOther = {}, {}
    for _, id in ipairs({ FIREBALL, 10207, 10199, 18809, 10216, 1237313 }) do
        local extra = critExtra(id)
        if not extra or extra <= 0 then igniteFire[#igniteFire + 1] = name(id) end
    end
    for _, id in ipairs({ FROSTBOLT, CONE_OF_COLD, ICE_LANCE, 400574, 10202, 25345, WRATH }) do
        if critExtra(id) then igniteOther[#igniteOther + 1] = name(id) end
    end
    talents({})
    emit(("mage: Ignite 5/5 missing on %d Fire spells, on %d other spells"):format(#igniteFire, #igniteOther))
    if #igniteFire > 0 then emit("FAIL Ignite 5/5 doesn't burn after a critical strike of " .. table.concat(igniteFire, ", ")) end
    if #igniteOther > 0 then emit("FAIL Ignite 5/5 burns after a critical strike of spells without Fire: " .. table.concat(igniteOther, ", ")) end

    -- Frostfire Bolt counts as Fire and Frost: Fire Vulnerability (5 x 3% Fire damage taken) raises it like Fireball,
    -- it gets the larger spell power of the two schools, and the lower resistance counts.
    local FROSTFIRE, VULNERABILITY = 1237313, 22959
    local function resistOf(id)
        local status, cs = checkSpell(id)
        return status == "ok" and cs.avgResist or nil
    end
    local frostfire = fx(FROSTFIRE)
    assume(VULNERABILITY, 5)
    local frostfireVuln, fireballVuln, boltVuln = fx(FROSTFIRE), fx(FIREBALL), fx(FROSTBOLT)
    assume(VULNERABILITY, nil)
    local spellBonus = GetSpellBonusDamage
    GetSpellBonusDamage = function(school) if school == 3 then return 500 end return spellBonus(school) end
    __FireEvent("SPELL_POWER_CHANGED")
    settle()
    local frostfireFire = fx(FROSTFIRE)
    GetSpellBonusDamage = spellBonus
    __FireEvent("SPELL_POWER_CHANGED")
    SpellCalc_settings.resOverrideFrost = 300
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local resistFrostfire, resistFrostbolt, resistFireball = resistOf(FROSTFIRE), resistOf(FROSTBOLT), resistOf(FIREBALL)
    SpellCalc_settings.resOverrideFrost = 0
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local frostfireCoef = A.spellInfo[FROSTFIRE].effects[1].coef
    emit(("mage: Frostfire Bolt %s, %s with Fire Vulnerability x5, %s with 500 Fire spell power; resisted %s against 300 Frost resistance (Frostbolt %s)"):format(
        tostring(frostfire.avg), tostring(frostfireVuln.avg), tostring(frostfireFire.avg), tostring(resistFrostfire), tostring(resistFrostbolt)))
    if not frostfire.avg or not near(frostfireVuln.avg, frostfire.avg * 1.15) or not near(fireballVuln.avg, (fireball.avg or 0) * 1.15) or not near(boltVuln.avg, bolt.avg) then
        emit("FAIL Fire Vulnerability x5 doesn't add 15% to Frostfire Bolt and Fireball only")
    end
    if frostfireFire.spellPower ~= 500 or not near(frostfireFire.avg, (frostfire.avg or 0) + 100 * frostfireCoef) then
        emit("FAIL Frostfire Bolt doesn't use the larger spell power of Fire and Frost")
    end
    if not resistFrostfire or not near(resistFrostfire, resistFireball) or not (resistFrostbolt and resistFrostbolt > resistFrostfire) then
        emit("FAIL Frostfire Bolt isn't checked against the lower of Fire and Frost resistance")
    end

    -- Arcane Subtlety 2/2 lowers the target's resistances by 15: Fireball against 150 Fire resistance is resisted
    -- like against 135 without the talent.
    local function resistWith(fire, ranks)
        SpellCalc_settings.resOverrideFire = fire
        __FireEvent("PLAYER_TARGET_CHANGED")
        talents(ranks)
        return resistOf(FIREBALL)
    end
    local resist135, resist150, resistSubtlety = resistWith(135, {}), resistWith(150, {}), resistWith(150, { [11210] = 2 })
    resistWith(0, {})
    emit(("mage: Fireball resisted %s against 150 Fire resistance, %s with Arcane Subtlety 2/2, %s against 135"):format(
        tostring(resist150), tostring(resistSubtlety), tostring(resist135)))
    if not resist135 or not resist150 or not (resist150 > resist135) or not near(resistSubtlety, resist135) then
        emit("FAIL Arcane Subtlety 2/2 doesn't lower the target's Fire resistance by 15")
    end

    -- Master of Elements 3/3: "Your Fire and Frost critical strikes will refund 30% of their base mana cost". The
    -- expected refund on spells that can crit; Blizzard's ticks, Fire Ward, Frost Ward and Ice Barrier can't.
    local BLIZZARD = 10187
    local noCrit = { BLIZZARD, FIRE_WARD, FROST_WARD, ICE_BARRIER }
    local before = {}
    for _, id in ipairs({ FIREBALL, FROSTBOLT, BLIZZARD, FIRE_WARD, FROST_WARD, ICE_BARRIER }) do before[id] = fx(id) end
    talents({ [29074] = 3 })
    local moeWrong = {}
    for _, id in ipairs({ FIREBALL, FROSTBOLT }) do
        local moe = fx(id)
        if not before[id].cost or not near(moe.cost, before[id].cost - A.spellInfo[id].baseCost * 0.3 * (moe.crit or 0) / 100) then
            moeWrong[#moeWrong + 1] = ("%s %s -> %s"):format(name(id), tostring(before[id].cost), tostring(moe.cost))
        end
    end
    for _, id in ipairs(noCrit) do
        local moe = fx(id)
        if not before[id].cost or not near(moe.cost, before[id].cost) then
            moeWrong[#moeWrong + 1] = ("%s %s -> %s"):format(name(id), tostring(before[id].cost), tostring(moe.cost))
        end
    end
    talents({})
    emit(("mage: Master of Elements 3/3: %d effective costs wrong"):format(#moeWrong))
    if #moeWrong > 0 then
        emit("FAIL Master of Elements 3/3 doesn't refund 30% of the base cost on critical strikes of Fireball and Frostbolt only: " .. table.concat(moeWrong, ", "))
    end

    local differ, examples = 0, {}
    for id, v in pairs(runAll("mage checked")) do
        if base[id] and math.abs(base[id] - v) > 1e-6 then
            differ = differ + 1
            if #examples < 4 then examples[#examples + 1] = ("%s %.2f -> %.2f"):format(name(id), base[id], v) end
        end
    end
    if differ > 0 then emit(("FAIL %d spells differ after the mage checks: %s"):format(differ, table.concat(examples, ", "))) end
end

-- Paladin. Consecration ticks through an area trigger (the tick spell has a part for every enemy and one for the
-- first enemies; shown together); Templar's Bulwark absorbs the paladin's maximum health; Hammer of the Righteous
-- deals 3 times the main hand's damage per second; Judgement of Command deals half its damage unless the target is
-- stunned (assumed in the settings); Light's Vigil shows the party heal its tooltip names; the Exorcist passive
-- replaces Exorcism with ranks that always crit Undead and Demons. Talents: Holy Power (critical heals), Two-Handed
-- Weapon Specialization (Holy damage too, with a two-hander), Consecrated Ground, Boundless Light. Oath of Light
-- (assumed on the heal target) adds a flat amount per level to three heals.
if __CLASS == "PALADIN" then
    -- A copy of the numbers: the addon recalculates a spell in place, so the tables themselves change later.
    local function fx(id, n)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { } end
        local e = cs.effects[n or 1] or { }
        return { avg = e.avg, min = e.min, max = e.max, ticks = e.ticks, crit = cs.critChance, critMult = cs.critMult,
            triggered = e.triggeredSpell }
    end
    local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-4 end
    local function baseOf(id, n)
        local info = A.spellInfo[id]
        local e = info and info.effects[n or 1]
        if not e then return nil, { } end
        return e.valueBase + e.valueRange / 2 + (math.min(60, info.maxLevel) - info.spellLevel) * (e.valuePerLevel or 0), e
    end
    local function talents(ranks)
        for i = #__TALENT_TREE, 1, -1 do
            __TALENT_RANKS[__TALENT_TREE[i].spellId] = nil
            __TALENT_TREE[i] = nil
        end
        for spellId, rank in pairs(ranks) do
            __TALENT_TREE[#__TALENT_TREE + 1] = { spellId = spellId, maxRanks = rank }
            __TALENT_RANKS[spellId] = rank
        end
        __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
        settle()
    end
    local function assume(spellId, stacks)
        SpellCalc_settings.assumedTargetAuras[spellId] = stacks
        A:UpdateAssumedTargetAuras()
        settle()
    end
    local function wield(itemId)
        __INVENTORY[16] = itemId
        __FireEvent("UNIT_INVENTORY_CHANGED", "player")
        settle()
    end
    local function target(t)
        __TARGET = t
        __FireEvent("PLAYER_TARGET_CHANGED")
        settle()
    end
    local CONSECRATION, BULWARK, HAMMER, JOC, VIGIL, VIGIL_HEAL = 20924, 1311015, 407632, 20966, 1311595, 1311596
    local EXORCISM, EXORCISM_ANY, HOLY_LIGHT, FLASH, SHOCK_HEAL, SHOCK_DAMAGE = 10314, 415073, 25292, 19943, 25903, 25902
    local OATH, STUN, GROUND, HOLY_POWER, TWO_HAND, BOUNDLESS = 1328548, 10308, 1310905, 5923, 20111, 1328550

    local cons = fx(CONSECRATION)
    local consBase, consData = baseOf(CONSECRATION)
    emit(("paladin: Consecration %s x %s"):format(tostring(cons.avg), tostring(cons.ticks)))
    if consBase ~= 12 + 27 or cons.ticks ~= 8 or (consData.coef or 0) <= 0 or not near(cons.avg, 39 + consData.coef * 400) then
        emit("FAIL Consecration rank 5 doesn't tick 8 times for 12 + 27 plus spell power")
    end

    local bulwark = fx(BULWARK)
    local health = A.stats.healthMax or 0
    emit(("paladin: Templar's Bulwark absorbs %s with %s maximum health"):format(tostring(bulwark.avg), tostring(health)))
    if health <= 0 or not near(bulwark.avg, health) then emit("FAIL Templar's Bulwark doesn't absorb 100% of maximum health") end

    local hammer = fx(HAMMER)
    local _, hammerData = baseOf(HAMMER)
    local dps = (A.stats.attackDmg.mainhand.min + A.stats.attackDmg.mainhand.max) / 2 / A.stats.attackSpeed.mainhand
    emit(("paladin: Hammer of the Righteous %s with %.2f weapon damage per second"):format(tostring(hammer.avg), dps))
    if hammerData.weaponDpsMult ~= 3 or not near(hammer.avg, hammerData.valueBase + 3 * dps) then
        emit("FAIL Hammer of the Righteous doesn't deal 3 times the main hand's damage per second")
    end

    -- Judgement of Command rank 5: 356 + 6.1 per level and 42.9% of spell power in the client data, halved
    local joc, exorcism = fx(JOC), fx(EXORCISM)
    local jocBase, jocData = baseOf(JOC)
    assume(STUN, 1)
    local jocStunned, exorcismStunned = fx(JOC), fx(EXORCISM)
    assume(STUN, nil)
    emit(("paladin: Judgement of Command %s, %s on a stunned target"):format(tostring(joc.avg), tostring(jocStunned.avg)))
    if jocBase ~= 178 or A.spellInfo[JOC].stunnedDamagePct ~= 100 or not near(joc.avg, jocBase + jocData.coef * 400)
        or math.abs(jocData.coef - 0.429 / 2) > 1e-6 then
        emit("FAIL Judgement of Command isn't stored with half its damage")
    end
    if not joc.avg or not near(jocStunned.avg, joc.avg * 2) then emit("FAIL Judgement of Command doesn't deal double damage to a stunned target") end
    if not near(exorcismStunned.avg, exorcism.avg) then emit("FAIL a stunned target changes Exorcism") end
    local stunOption
    for _, group in pairs(A.AssumedTargetAuraSettings()) do
        if type(group) == "table" and group.type == "group" and group.args["aura" .. STUN] then stunOption = group.args["aura" .. STUN].name end
    end
    if type(stunOption) ~= "string" or not stunOption:find("Stunned or incapacitated target", 1, true) then
        emit("FAIL the stunned target option isn't offered as \"Stunned or incapacitated target (...)\": " .. tostring(stunOption))
    end

    local vigil, vigilHeal = fx(VIGIL), fx(VIGIL_HEAL)
    local vigilBase, vigilData = baseOf(VIGIL_HEAL)
    emit(("paladin: Light's Vigil heals each party member for %s"):format(tostring(vigilHeal.avg)))
    if vigil.triggered ~= VIGIL_HEAL or not vigilBase or not near(vigilHeal.avg, vigilBase + vigilData.coef * 700) or (vigilData.coef or 0) <= 0 then
        emit("FAIL Light's Vigil doesn't show the party heal named in its tooltip")
    end

    -- Exorcist: the client reports the override; Undead and Demons are always crit
    local any = fx(EXORCISM_ANY)
    __SPELL_OVERRIDES[EXORCISM] = EXORCISM_ANY
    local handled = A:GetHandledSpellID(EXORCISM)
    __SPELL_OVERRIDES[EXORCISM] = nil
    target({ name = "Risen Guard", level = 60, creatureType = { "Undead", 6 }, class = "WARRIOR", isPlayer = false })
    local anyUndead, plainUndead = fx(EXORCISM_ANY), fx(EXORCISM)
    target({ name = "Defias Thug", level = 60, creatureType = { "Humanoid", 7 }, class = "WARRIOR", isPlayer = false })
    local anyHumanoid = fx(EXORCISM_ANY)
    target(nil)
    emit(("paladin: Exorcism %s, %s as replaced by Exorcist (crit %s%%, %s%% against Undead)"):format(tostring(exorcism.avg), tostring(any.avg),
        tostring(any.crit), tostring(anyUndead.crit)))
    if handled ~= EXORCISM_ANY or A:GetHandledSpellID(EXORCISM) ~= EXORCISM then emit("FAIL a replaced Exorcism isn't calculated as the spell that replaces it") end
    if not any.avg or not exorcism.avg or any.avg <= exorcism.avg then emit("FAIL the Exorcism ranks of Exorcist aren't generated with their own values") end
    if anyUndead.crit ~= 100 or not near(anyHumanoid.crit, any.crit) or not near(plainUndead.crit, exorcism.crit) then
        emit("FAIL Exorcism with Exorcist doesn't always crit Undead, or crits other targets or the plain spell more often")
    end

    -- Holy Power 5/5: critical heals for 175%; Two-Handed Weapon Specialization 3/3: 6% Holy damage with a two-hander
    local light, shockDamage = fx(HOLY_LIGHT), fx(SHOCK_DAMAGE)
    talents({ [HOLY_POWER] = 5, [TWO_HAND] = 3 })
    local lightPower, exorcismUnarmed = fx(HOLY_LIGHT), fx(EXORCISM)
    __WEAPONS[90001] = { subclass = Enum.ItemWeaponSubclass.Mace2H, low = 5, high = 9, speed = 2.9 }
    __WEAPONS[90002] = { subclass = Enum.ItemWeaponSubclass.Mace1H, low = 3, high = 7, speed = 2.6 }
    wield(90001)
    local exorcismTwoHand, lightTwoHand = fx(EXORCISM), fx(HOLY_LIGHT)
    wield(90002)
    local exorcismOneHand = fx(EXORCISM)
    wield(nil)
    talents({})
    emit(("paladin: Holy Light crits for x%s, x%s with Holy Power 5/5; Exorcism %s, %s with Two-Handed Weapon Specialization 3/3 and a two-hander"):format(
        tostring(light.critMult), tostring(lightPower.critMult), tostring(exorcism.avg), tostring(exorcismTwoHand.avg)))
    if not near(light.critMult, 1.5) or not near(lightPower.critMult, 1.75) or not near(exorcismUnarmed.critMult, exorcism.critMult) then
        emit("FAIL Holy Power 5/5 doesn't raise critical heals to 175%, or changes damage crits")
    end
    if not near(exorcismTwoHand.avg, (exorcism.avg or 0) * 1.06) or not near(exorcismUnarmed.avg, exorcism.avg) or not near(exorcismOneHand.avg, exorcism.avg)
        or not near(lightTwoHand.avg, light.avg) then
        emit("FAIL Two-Handed Weapon Specialization 3/3 doesn't add 6% Holy damage with a two-hander only")
    end

    -- The two-hander's item data arrives after the inventory event (first login, a cleared cache), then it breaks and
    -- is repaired: the talent and the weapon's speed follow without another UNIT_INVENTORY_CHANGED.
    do
        __UNCACHED[90001] = true
        __DURABILITY[16] = { 100, 100 }
        talents({ [TWO_HAND] = 3 })
        wield(90001)
        local uncached = fx(EXORCISM)
        __UNCACHED[90001] = nil
        __FireEvent("GET_ITEM_INFO_RECEIVED", 90001, true)
        settle()
        local arrived, speedArrived = fx(EXORCISM), A.stats.baseAttackSpeed.mainhand
        __DURABILITY[16] = { 0, 100 }
        __FireEvent("UPDATE_INVENTORY_DURABILITY")
        settle()
        local brokenWeapon, speedBroken = fx(EXORCISM), A.stats.baseAttackSpeed.mainhand
        __DURABILITY[16] = { 100, 100 }
        __FireEvent("UPDATE_INVENTORY_DURABILITY")
        settle()
        local repaired = fx(EXORCISM)
        __DURABILITY[16] = nil
        wield(nil)
        talents({})
        emit(("paladin: Exorcism %s while the two-hander's data is missing, %s once it arrives (speed %s), %s broken (speed %s), %s repaired"):format(
            tostring(uncached.avg), tostring(arrived.avg), tostring(speedArrived), tostring(brokenWeapon.avg), tostring(speedBroken), tostring(repaired.avg)))
        if not near(uncached.avg, exorcism.avg) or not near(arrived.avg, (exorcism.avg or 0) * 1.06) or speedArrived ~= 2.9 then
            emit("FAIL Two-Handed Weapon Specialization doesn't follow a two-hander whose item data arrives late")
        end
        if not near(brokenWeapon.avg, exorcism.avg) or speedBroken ~= 2 or not near(repaired.avg, (exorcism.avg or 0) * 1.06) then
            emit("FAIL Two-Handed Weapon Specialization doesn't follow a two-hander that breaks and is repaired")
        end
    end

    -- A client with a decimal comma (German: "Tempo 2,90"): the weapon's speed and damage are still read.
    do
        local getTooltip = C_TooltipInfo.GetItemByID
        C_TooltipInfo.GetItemByID = function(id)
            if id ~= 90001 then return getTooltip(id) end
            return { lines = { { leftText = "Zweihand", rightText = "Streitkolben" }, { leftText = "5 - 9 Schaden", rightText = "Tempo 2,90" } } }
        end
        wield(90001)
        local speed, low, high = A.stats.baseAttackSpeed.mainhand, A.stats.weaponBaseDamage.mainhand.min, A.stats.weaponBaseDamage.mainhand.max
        C_TooltipInfo.GetItemByID = getTooltip
        wield(nil)
        emit(("paladin: German weapon tooltip: speed %s, damage %s - %s"):format(tostring(speed), tostring(low), tostring(high)))
        if speed ~= 2.9 or low ~= 5 or high ~= 9 then emit("FAIL a weapon speed with a decimal comma isn't read") end
    end

    -- Oath of Light on the heal target; Boundless Light 2/2 only without it
    local flash, shockHeal = fx(FLASH), fx(SHOCK_HEAL)
    assume(OATH, 1)
    local lightOath, flashOath, shockOath, shockDamageOath = fx(HOLY_LIGHT), fx(FLASH), fx(SHOCK_HEAL), fx(SHOCK_DAMAGE)
    talents({ [BOUNDLESS] = 2 })
    local shockOathBoundless = fx(SHOCK_HEAL)
    assume(OATH, nil)
    local shockBoundless, shockDamageBoundless, lightBoundless = fx(SHOCK_HEAL), fx(SHOCK_DAMAGE), fx(HOLY_LIGHT)
    talents({})
    emit(("paladin: Oath of Light: Holy Light %s -> %s, Flash of Light %s -> %s, Holy Shock %s -> %s; Boundless Light 2/2: Holy Shock heal crit %s%% -> %s%%"):format(
        tostring(light.avg), tostring(lightOath.avg), tostring(flash.avg), tostring(flashOath.avg), tostring(shockHeal.avg), tostring(shockOath.avg),
        tostring(shockHeal.crit), tostring(shockBoundless.crit)))
    -- The client's hotfix raised the amounts per level; the table export gave 400 / 115 / 230 at level 60.
    if not light.avg or math.abs((lightOath.avg or 0) - light.avg - 600) > 0.01 or math.abs((flashOath.avg or 0) - flash.avg - 350) > 0.01
        or math.abs((shockOath.avg or 0) - shockHeal.avg - 600) > 0.01 then
        emit("FAIL Oath of Light doesn't add 600 / 350 / 600 to Holy Light, Flash of Light and Holy Shock at level 60")
    end
    if not near(shockDamageOath.avg, shockDamage.avg) then emit("FAIL Oath of Light changes Holy Shock's damage") end
    if not near(shockBoundless.crit, (shockHeal.crit or 0) + 30) or not near(shockOathBoundless.crit, shockHeal.crit)
        or not near(shockDamageBoundless.crit, shockDamage.crit) or not near(lightBoundless.crit, light.crit) then
        emit("FAIL Boundless Light 2/2 doesn't add 30% critical strike chance to Holy Shock heals without Oath of Light only")
    end

    -- Consecrated Ground 2/2: Consecration always, other Holy damage against the first enemies in it
    talents({ [GROUND] = 2 })
    local consGround, exorcismGround = fx(CONSECRATION), fx(EXORCISM)
    assume(GROUND, 1)
    local consInside, exorcismInside, lightInside = fx(CONSECRATION), fx(EXORCISM), fx(HOLY_LIGHT)
    talents({})
    local exorcismNoTalent = fx(EXORCISM)
    assume(GROUND, nil)
    emit(("paladin: Consecrated Ground 2/2: Consecration %s -> %s; Exorcism %s -> %s against the first enemies in it"):format(
        tostring(cons.avg), tostring(consGround.avg), tostring(exorcism.avg), tostring(exorcismInside.avg)))
    if not near(consGround.avg, (cons.avg or 0) * 1.1) or not near(consInside.avg, (cons.avg or 0) * 1.1) then
        emit("FAIL Consecrated Ground 2/2 doesn't add 10% to Consecration (once)")
    end
    if not near(exorcismGround.avg, exorcism.avg) or not near(exorcismInside.avg, (exorcism.avg or 0) * 1.1) or not near(exorcismNoTalent.avg, exorcism.avg)
        or not near(lightInside.avg, light.avg) then
        emit("FAIL Consecrated Ground 2/2 doesn't add 10% Holy damage against the first enemies in the Consecration only")
    end

    -- Holy Shock triggers its heal or its damage: both show done until out of mana, with the casts its mana allows
    local HOLY_SHOCK = 20930
    local shockStatus, shockCs = checkSpell(HOLY_SHOCK)
    local withoutOom = {}
    for i, e in ipairs(shockStatus == "ok" and shockCs.effects or {}) do
        local child = e.spellData
        if not child or child.castingData.castsToOom ~= shockCs.castingData.castsToOom or not (child.effects[1].doneToOom > 0) then
            withoutOom[#withoutOom + 1] = "effect " .. i
        end
    end
    tooltipFor(HOLY_SHOCK)
    local shockLines = table.concat(GameTooltip.__lines, " / ")
    emit(("paladin: Holy Shock %s casts until out of mana, heal and damage %s"):format(shockStatus == "ok" and tostring(shockCs.castingData.castsToOom) or shockStatus,
        #withoutOom == 0 and "the same" or table.concat(withoutOom, ", ") .. " without"))
    if shockStatus ~= "ok" or not (shockCs.castingData.castsToOom > 0) or #withoutOom > 0 or not shockLines:find("HOOM", 1, true) or not shockLines:find("DOOM", 1, true) then
        emit("FAIL Holy Shock's heal and damage don't show done until out of mana: " .. shockLines)
    end

    -- Battlegear of Eternal Justice, 3 pieces: "20% chance to regain 100 mana when you cast a Judgement". The bonus
    -- has the class mask of the Judgement spell; the addon calculates the active seal's judgement.
    local function costOf(id)
        local status, cs = checkSpell(id)
        return status == "ok" and cs.effectiveCost or nil
    end
    __AURAS.player = { { name = __SPELL_NAMES[20293], spellId = 20293, applications = 1, sourceUnit = "player",
        auraInstanceID = 901, duration = 30, expirationTime = 0, isHelpful = true } }
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    local judged = A.judgementSpell
    local judgementCost = costOf(judged)
    -- Swift Judgement (Protection talent) judges the seal like Judgement
    local SWIFT_JUDGEMENT = 1310994
    local swiftHandled, swiftLines = A:GetHandledSpellID(SWIFT_JUDGEMENT), tooltipFor(SWIFT_JUDGEMENT)
    emit(("paladin: Swift Judgement is calculated as spell %s, %s tooltip lines"):format(tostring(swiftHandled), tostring(swiftLines)))
    if not judged or swiftHandled ~= judged or not swiftLines or swiftLines == 0 then emit("FAIL Swift Judgement isn't calculated as the active seal's judgement") end
    -- The Judgement spell itself (as on the action bar or in the spell book) shows the active seal's judgement
    local judgementLines = tooltipFor(A.CONST.JUDGEMENT_ID) and table.concat(GameTooltip.__lines, "\n") or ""
    local judgedLines = tooltipFor(judged) and table.concat(GameTooltip.__lines, "\n") or ""
    emit(("paladin: Judgement's tooltip with Seal of Righteousness up: %d lines, %s the judgement's"):format(select(2, judgementLines:gsub("\n", "")) + 1,
        judgementLines == judgedLines and "the same as" or "not"))
    if judgementLines == "" or judgementLines ~= judgedLines then emit("FAIL Judgement's tooltip doesn't show the active seal's judgement") end
    __INVENTORY = { [15] = 21397, [16] = 21395, [11] = 21396 }
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    settle()
    local judgementSet = costOf(judged)
    __INVENTORY = {}
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    settle()
    local judgementAfter = costOf(judged)
    __AURAS.player = {}
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    emit(("paladin: Judgement (spell %s) effective cost %s, %s with 3 pieces of Battlegear of Eternal Justice"):format(tostring(judged),
        tostring(judgementCost), tostring(judgementSet)))
    if judged == A.CONST.JUDGEMENT_ID or not judgementCost or not near(judgementSet, judgementCost - 20) or not near(judgementAfter, judgementCost) then
        emit("FAIL Battlegear of Eternal Justice 3 pieces doesn't lower Judgement's effective cost by 20% of 100 mana")
    end

    -- Illumination 5/5: a critical heal (and Holy Shock) gives back 70% of the spell's base mana cost (14% per rank)
    local function costs(id)
        local status, cs = checkSpell(id)
        return status == "ok" and { cost = cs.effectiveCost, crit = cs.critChance } or { }
    end
    local lightCost, exorcismCost = costs(HOLY_LIGHT), costs(EXORCISM)
    talents({ [20210] = 5 })
    local lightIllumination, exorcismIllumination = costs(HOLY_LIGHT), costs(EXORCISM)
    talents({})
    local lightRefund = A.spellInfo[HOLY_LIGHT].baseCost * 0.70 * (lightIllumination.crit or 0) / 100
    emit(("paladin: Holy Light effective cost %s, %s with Illumination 5/5 (crit %s%%); Exorcism %s, %s"):format(tostring(lightCost.cost),
        tostring(lightIllumination.cost), tostring(lightIllumination.crit), tostring(exorcismCost.cost), tostring(exorcismIllumination.cost)))
    if not lightCost.cost or not near(lightIllumination.cost, lightCost.cost - lightRefund) or not near(exorcismIllumination.cost, exorcismCost.cost) then
        emit("FAIL Illumination 5/5 doesn't give back 70% of a heal's base cost on a crit, or gives mana for damage")
    end

    -- Divine Precision 2/2: 4% hit per rank for the Holy spells in its class mask, Holy Strike (melee) included
    local HOLY_STRIKE = 10333
    local function hitOf(id)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { } end
        return { hit = cs.hitChance, base = cs.hitChanceBase, bonus = cs.hitChanceBonus }
    end
    local strike, hammerHit, exorcismHit = hitOf(HOLY_STRIKE), hitOf(HAMMER), hitOf(EXORCISM)
    talents({ [1310904] = 2 })
    local strikePrecision, hammerPrecision, exorcismPrecision = hitOf(HOLY_STRIKE), hitOf(HAMMER), hitOf(EXORCISM)
    talents({})
    emit(("paladin: Divine Precision 2/2: Holy Strike hit %s%% -> %s%%, Exorcism %s%% -> %s%%"):format(tostring(strike.hit), tostring(strikePrecision.hit),
        tostring(exorcismHit.hit), tostring(exorcismPrecision.hit)))
    if not strike.bonus or not near(strikePrecision.bonus, strike.bonus + 8) or not near(strikePrecision.hit, math.min(100, strike.base + strike.bonus + 8))
        or not near(exorcismPrecision.bonus, (exorcismHit.bonus or 0) + 8) then
        emit("FAIL Divine Precision 2/2 doesn't add 8% hit to Holy Strike and Exorcism")
    end
    if not near(hammerPrecision.hit, hammerHit.hit) or not near(hammerPrecision.bonus, hammerHit.bonus) then
        emit("FAIL Divine Precision changes the hit chance of Hammer of the Righteous")
    end

    local differ, examples = 0, {}
    for id, v in pairs(runAll("paladin checked")) do
        if base[id] and math.abs(base[id] - v) > 1e-6 then
            differ = differ + 1
            if #examples < 4 then examples[#examples + 1] = ("%s %.2f -> %.2f"):format(name(id), base[id], v) end
        end
    end
    if differ > 0 then emit(("FAIL %d spells differ after the paladin checks: %s"):format(differ, table.concat(examples, ", "))) end
end

-- Priest. Every rank of Penance is a dummy whose volleys are fired by other spells (the generator finds them
-- through the tooltip); Contingency Plan shows the heal and the absorb its tooltip names; Dark Sacrifice gives its
-- mana plus the priest's Spirit; Power Word: Shield scales with healing power. Talents: Divine Aegis (extra on a
-- critical heal), Improved Mind Flay (rising ticks, shown as their average), and three that depend on a state of
-- the target assumed in the settings: Renewed Hope (Weakened Soul), Power in Light (the priest's Holy Fire or
-- Shadow Word: Pain), Early Demise (low health). Spirit Tap lets half the mana regeneration continue while casting.
if __CLASS == "PRIEST" then
    -- A copy of the numbers: the addon recalculates a spell in place, so the tables themselves change later.
    local function fx(id, n)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { } end
        local e = cs.effects[n or 1] or { }
        return { avg = e.avg, avgCrit = e.avgCrit, critExtra = e.critExtraAvg, ticks = e.ticks, crit = cs.critChance, spellPower = e.spellPower }
    end
    local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-4 end
    local function baseOf(id, n)
        local info = A.spellInfo[id]
        local e = info and info.effects[n or 1]
        if not e then return nil, { } end
        return e.valueBase + e.valueRange / 2 + (math.min(60, info.maxLevel) - info.spellLevel) * (e.valuePerLevel or 0), e
    end
    local function talents(ranks)
        for i = #__TALENT_TREE, 1, -1 do
            __TALENT_RANKS[__TALENT_TREE[i].spellId] = nil
            __TALENT_TREE[i] = nil
        end
        for spellId, rank in pairs(ranks) do
            __TALENT_TREE[#__TALENT_TREE + 1] = { spellId = spellId, maxRanks = rank }
            __TALENT_RANKS[spellId] = rank
        end
        __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
        settle()
    end
    local function assume(spellId, stacks)
        SpellCalc_settings.assumedTargetAuras[spellId] = stacks
        A:UpdateAssumedTargetAuras()
        settle()
    end
    local PENANCE, PENANCE_HEAL, PENANCE_DAMAGE, PLAN, SACRIFICE, SHIELD = 1316995, 1316991, 1316993, 1277640, 1277328, 10901
    local FLASH, SMITE, HOLY_FIRE, DEATH, MIND_BLAST, MIND_FLAY, SHADOWGUARD = 10917, 10934, 15261, 1309636, 10947, 18807, 28382
    local AEGIS, HOPE, LIGHT, DEMISE, IMPROVED_FLAY, WEAKENED_SOUL, SPIRIT_TAP = 431622, 425280, 1309969, 1310076, 1225139, 6788, 15271

    local penanceHeal, penanceDamage = fx(PENANCE, 1), fx(PENANCE, 2)
    local volleyHeal, volleyHealData = baseOf(PENANCE_HEAL)
    local volleyDamage, volleyDamageData = baseOf(PENANCE_DAMAGE)
    emit(("priest: Penance rank 4 heals %s x %s or deals %s x %s"):format(tostring(penanceHeal.avg), tostring(penanceHeal.ticks),
        tostring(penanceDamage.avg), tostring(penanceDamage.ticks)))
    -- The heal is the client's hotfix, twice the table export's 425.
    if volleyHeal ~= 850 or volleyDamage ~= 92 or penanceHeal.ticks ~= 3 or penanceDamage.ticks ~= 3
        or not near(penanceHeal.avg, 850 + (volleyHealData.coef or 0) * 700) or not near(penanceDamage.avg, 92 + (volleyDamageData.coef or 0) * 400) then
        emit("FAIL Penance rank 4 isn't 3 volleys of 850 healing or 92 damage plus spell power")
    end
    for _, id in ipairs({ 402174, 1240720, 1240721 }) do
        if not A.spellInfo[id] or #A.spellInfo[id].effects ~= 2 then emit("FAIL Penance [" .. id .. "] has no heal and damage volleys") end
    end

    local planHeal, planAbsorb = fx(PLAN, 1), fx(PLAN, 2)
    local planHealBase, planHealData = baseOf(PLAN, 1)
    emit(("priest: Contingency Plan heals %s x %s and absorbs %s"):format(tostring(planHeal.avg), tostring(planHeal.ticks), tostring(planAbsorb.avg)))
    if planHealBase ~= 134 or planHeal.ticks ~= 5 or not near(planHeal.avg, 134 + (planHealData.coef or 0) * 700) or (planHealData.coef or 0) <= 0
        or not near(planAbsorb.avg, 926) then
        emit("FAIL Contingency Plan rank 5 isn't a heal of 134 plus spell power every 3 s for 15 s and an absorb of 926")
    end

    local sacrifice = fx(SACRIFICE)
    local spirit = A.stats.spirit or 0
    emit(("priest: Dark Sacrifice restores %s x %s with %s Spirit"):format(tostring(sacrifice.avg), tostring(sacrifice.ticks), tostring(spirit)))
    if spirit <= 0 or sacrifice.ticks ~= 5 or not near(sacrifice.avg, 320 + spirit / 5) then
        emit("FAIL Dark Sacrifice rank 5 doesn't restore 5 x 320 mana plus the priest's Spirit")
    end

    local shield = fx(SHIELD)
    local shieldBase, shieldData = baseOf(SHIELD)
    emit(("priest: Power Word: Shield absorbs %s with %s healing power"):format(tostring(shield.avg), tostring(A.stats.spellHealing)))
    if A.stats.spellHealing == A.stats.spellPower[2] or not near(shield.spellPower, A.stats.spellHealing)
        or not near(shield.avg, shieldBase + shieldData.coef * A.stats.spellHealing) then
        emit("FAIL Power Word: Shield doesn't scale with healing power")
    end
    -- 10% of healing power on every rank in Forever's data, no Classic cut below level 20 (the outleveled-rank rule
    -- cuts the bonus of low ranks instead)
    local shieldCoefs = {}
    for _, id in ipairs({ 17, 592, 600, SHIELD }) do
        local e = A.spellInfo[id] and A.spellInfo[id].effects[1]
        if not e or not near(e.coef, 0.1) then shieldCoefs[#shieldCoefs + 1] = name(id) .. " " .. tostring(e and e.coef) end
    end
    if #shieldCoefs > 0 then emit("FAIL Power Word: Shield ranks without 10% of healing power: " .. table.concat(shieldCoefs, ", ")) end

    -- Auras on the heal target count for heals, not for absorbs: Mortal Strike halves Contingency Plan's heal, not its
    -- absorb; Amplify Magic (+225 healing taken), Dampen Magic (-270) and Wound Poison (-165 per application) change
    -- the healing power of Flash Heal, not of Power Word: Shield. Dampen Magic's -135 spell damage taken lowers Smite
    -- like Amplify Magic's +113 raises it. Less healing power takes a heal below its base, never below 0.
    local MORTAL_STRIKE, AMPLIFY, DAMPEN, WOUND_POISON, RENEW9 = 27580, 10170, 10174, 13224, 10929
    local flashCoef, smiteCoef = A.spellInfo[FLASH].effects[1].coef, A.spellInfo[SMITE].effects[1].coef
    local flashPlain, smitePlain = fx(FLASH), fx(SMITE)
    assume(MORTAL_STRIKE, 1)
    local planHealMs, planAbsorbMs = fx(PLAN, 1), fx(PLAN, 2)
    assume(MORTAL_STRIKE, nil)
    assume(AMPLIFY, 1)
    local flashAmplify, shieldAmplify = fx(FLASH), fx(SHIELD)
    assume(AMPLIFY, nil)
    assume(DAMPEN, 1)
    local flashDampen, smiteDampen, shieldDampen = fx(FLASH), fx(SMITE), fx(SHIELD)
    assume(DAMPEN, nil)
    assume(WOUND_POISON, 5)
    local flashWound = fx(FLASH)
    __SPELL_HEALING = 0
    __FireEvent("PLAYER_DAMAGE_DONE_MODS", "player")
    settle()
    local renewWound = fx(RENEW9)
    __SPELL_HEALING = 700
    __FireEvent("PLAYER_DAMAGE_DONE_MODS", "player")
    assume(WOUND_POISON, nil)
    emit(("priest: Mortal Strike on the target: Contingency Plan heals %s and absorbs %s; Flash Heal %s, %s with Amplify Magic, %s with Dampen Magic, %s with 5 Wound Poisons; Power Word: Shield %s / %s"):format(
        tostring(planHealMs.avg), tostring(planAbsorbMs.avg), tostring(flashPlain.avg), tostring(flashAmplify.avg), tostring(flashDampen.avg),
        tostring(flashWound.avg), tostring(shieldAmplify.avg), tostring(shieldDampen.avg)))
    if not near(planHealMs.avg, (planHeal.avg or 0) * 0.5) or not near(planAbsorbMs.avg, planAbsorb.avg) then
        emit("FAIL Mortal Strike on the target doesn't halve Contingency Plan's heal only, not its absorb")
    end
    if not near(shieldAmplify.avg, shield.avg) or not near(shieldDampen.avg, shield.avg) then
        emit("FAIL Amplify Magic or Dampen Magic on the target changes Power Word: Shield")
    end
    if not near(flashAmplify.avg, (flashPlain.avg or 0) + 225 * flashCoef) or not near(flashDampen.avg, (flashPlain.avg or 0) - 270 * flashCoef)
        or not near(flashWound.avg, (flashPlain.avg or 0) - 825 * flashCoef) then
        emit("FAIL Amplify Magic, Dampen Magic and Wound Poison x5 don't change Flash Heal's healing power by +225, -270 and -825")
    end
    if not near(smiteDampen.avg, (smitePlain.avg or 0) - 135 * smiteCoef) then emit("FAIL Dampen Magic doesn't lower Smite's spell power by 135") end
    if renewWound.avg ~= 0 then emit("FAIL Renew rank 9 with 5 Wound Poisons and no healing power ticks for " .. tostring(renewWound.avg) .. ", expected 0") end

    -- Twin Disciplines 5/5: its class mask names the heal Prayer of Mending jumps with (the client's tooltip of the
    -- cast spell multiplies by it); the addon calculates the cast spell.
    local POM = 1240827
    local pom = fx(POM)
    talents({ [1225132] = 5 })
    local pomTwin = fx(POM)
    talents({})
    emit(("priest: Prayer of Mending heals %s, %s with Twin Disciplines 5/5"):format(tostring(pom.avg), tostring(pomTwin.avg)))
    if not pom.avg or not near(pomTwin.avg, pom.avg * 1.05) then emit("FAIL Twin Disciplines 5/5 doesn't add 5% to Prayer of Mending") end

    -- Divine Aegis 3/3: 15% of a critical heal on top
    local flash, smite = fx(FLASH), fx(SMITE)
    talents({ [AEGIS] = 3 })
    local flashAegis, smiteAegis = fx(FLASH), fx(SMITE)
    -- Penance and Prayer of Mending count the shield in their totals, so their tooltips say so too
    local penanceAegis, aegisLines = fx(PENANCE, 1), {}
    for _, id in ipairs({ PENANCE, POM }) do
        tooltipFor(id)
        local lines = table.concat(GameTooltip.__lines, " / ")
        if not lines:find("absorbed", 1, true) then aegisLines[#aegisLines + 1] = name(id) end
    end
    talents({})
    if not near(penanceAegis.critExtra, (penanceAegis.avgCrit or 0) * 0.15) or #aegisLines > 0 then
        emit("FAIL Divine Aegis 3/3 has no shield on Penance's channel, or no \"absorbed\" line in the tooltip of " .. table.concat(aegisLines, ", "))
    end
    emit(("priest: Flash Heal crits for %s, Divine Aegis 3/3 absorbs %s more"):format(tostring(flash.avgCrit), tostring(flashAegis.critExtra)))
    if flash.critExtra or not flash.avgCrit or not near(flashAegis.critExtra, flash.avgCrit * 0.15) or smiteAegis.critExtra then
        emit("FAIL Divine Aegis 3/3 doesn't add 15% of a critical heal, or adds it to damage")
    end

    -- Renewed Hope 5/5 on a target with Weakened Soul
    local volley, guard = fx(PENANCE_HEAL), fx(SHADOWGUARD)
    talents({ [HOPE] = 5 })
    local flashHopeOff = fx(FLASH)
    assume(WEAKENED_SOUL, 1)
    local flashHope, volleyHope, smiteHope, guardHope = fx(FLASH), fx(PENANCE_HEAL), fx(SMITE), fx(SHADOWGUARD)
    talents({})
    local flashSoulOnly = fx(FLASH)
    assume(WEAKENED_SOUL, nil)
    emit(("priest: Flash Heal crit %s%%, %s%% with Renewed Hope 5/5 on a Weakened Soul target"):format(tostring(flash.crit), tostring(flashHope.crit)))
    if not near(flashHope.crit, (flash.crit or 0) + 10) or not near(volleyHope.crit, (volley.crit or 0) + 10) then
        emit("FAIL Renewed Hope 5/5 doesn't add 10% critical strike chance to Flash Heal and Penance's heal on a Weakened Soul target")
    end
    if not near(flashHopeOff.crit, flash.crit) or not near(flashSoulOnly.crit, flash.crit) or not near(smiteHope.crit, smite.crit)
        or not near(guardHope.crit, guard.crit) then
        emit("FAIL Renewed Hope changes heals without Weakened Soul or without the talent, or changes damage spells")
    end

    -- Power in Light 5/5 against a target with the priest's Holy Fire or Shadow Word: Pain
    local fire, volleyDmg = fx(HOLY_FIRE), fx(PENANCE_DAMAGE)
    talents({ [LIGHT] = 5 })
    local smiteLightOff = fx(SMITE)
    assume(LIGHT, 1)
    local smiteLight, volleyLight, fireLight, flashLight = fx(SMITE), fx(PENANCE_DAMAGE), fx(HOLY_FIRE), fx(FLASH)
    talents({})
    assume(LIGHT, nil)
    emit(("priest: Smite %s, %s with Power in Light 5/5 against a target with Holy Fire or Shadow Word: Pain"):format(tostring(smite.avg), tostring(smiteLight.avg)))
    if not smite.avg or not near(smiteLight.avg, smite.avg * 1.1) or not near(volleyLight.avg, (volleyDmg.avg or 0) * 1.1) then
        emit("FAIL Power in Light 5/5 doesn't add 10% to Smite and Penance's damage against an afflicted target")
    end
    if not near(smiteLightOff.avg, smite.avg) or not near(fireLight.avg, fire.avg) or not near(flashLight.avg, flash.avg) then
        emit("FAIL Power in Light changes Smite without the target state, or changes Holy Fire or Flash Heal")
    end

    -- Early Demise 2/2 against a target at low health
    local death, blast = fx(DEATH), fx(MIND_BLAST)
    talents({ [DEMISE] = 2 })
    local deathOff = fx(DEATH)
    assume(DEMISE, 1)
    local deathLow, blastLow = fx(DEATH), fx(MIND_BLAST)
    talents({})
    assume(DEMISE, nil)
    emit(("priest: Shadow Word: Death crit %s%%, %s%% with Early Demise 2/2 at low health"):format(tostring(death.crit), tostring(deathLow.crit)))
    if not near(deathLow.crit, (death.crit or 0) + 30) or not near(deathOff.crit, death.crit) or not near(blastLow.crit, blast.crit) then
        emit("FAIL Early Demise 2/2 doesn't add 30% critical strike chance to Shadow Word: Death at low health only")
    end

    -- Improved Mind Flay 2/2: 3 ticks of 1, 1.35 and 1.35^2 times the tick (35% at 2/2 is the client's hotfix of the
    -- talent's rank curve; the table export had 10% / 20%)
    local flay = fx(MIND_FLAY)
    talents({ [IMPROVED_FLAY] = 2 })
    local flayImproved, blastImproved = fx(MIND_FLAY), fx(MIND_BLAST)
    talents({})
    emit(("priest: Mind Flay %s x %s, %s on average with Improved Mind Flay 2/2"):format(tostring(flay.avg), tostring(flay.ticks), tostring(flayImproved.avg)))
    if flay.ticks ~= 3 or not near(flayImproved.avg, (flay.avg or 0) * (1 + 1.35 + 1.35 * 1.35) / 3) or not near(blastImproved.avg, blast.avg) then
        emit("FAIL Improved Mind Flay 2/2 doesn't make each of the 3 ticks 35% larger than the one before")
    end

    -- Spirit Tap: half the mana regeneration while casting
    local castingBefore = A.stats.manaRegCasting
    __AURAS.player = { { name = __SPELL_NAMES[SPIRIT_TAP], spellId = SPIRIT_TAP, applications = 1, sourceUnit = "player",
        auraInstanceID = 902, duration = 15, expirationTime = 0, isHelpful = true } }
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    local castingTap, regen = A.stats.manaRegCasting, A.stats.manaRegBase
    __AURAS.player = {}
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    emit(("priest: mana regeneration while casting %s, %s with Spirit Tap (%s when not casting)"):format(tostring(castingBefore), tostring(castingTap), tostring(regen)))
    if regen <= 0 or not near(castingTap, castingBefore + regen * 0.5) or not near(A.stats.manaRegCasting, castingBefore) then
        emit("FAIL Spirit Tap doesn't let 50% of the mana regeneration continue while casting")
    end

    for spellId, label in pairs({ [LIGHT] = "Your Holy Fire or Shadow Word: Pain on the target", [DEMISE] = "Target at or below 20% health" }) do
        local option
        for _, group in pairs(A.AssumedTargetAuraSettings()) do
            if type(group) == "table" and group.type == "group" and group.args["aura" .. spellId] then option = group.args["aura" .. spellId].name end
        end
        if type(option) ~= "string" or not option:find(label, 1, true) then
            emit(("FAIL the target state \"%s\" isn't offered under that name: %s"):format(label, tostring(option)))
        end
    end

    -- A bonus that adds a triggered spell to a spell (Vestments of Transcendence's 8 pieces: Greater Heal also heals
    -- over time), then is removed again
    local GREATER_HEAL = 25314
    A.stats.spellModAddTriggerSpell[GREATER_HEAL] = { val = 22009, buffs = {} }
    A:TriggerUpdate()
    settle()
    local addStatus, added = checkSpell(GREATER_HEAL)
    local addedSpell = addStatus == "ok" and added.effects[2] and added.effects[2].triggeredSpell or tostring(added):gsub("\n.*", "")
    A.stats.spellModAddTriggerSpell[GREATER_HEAL].val = 0
    A:TriggerUpdate()
    settle()
    local removeStatus, removed = checkSpell(GREATER_HEAL)
    local left = removeStatus == "ok" and #removed.effects or tostring(removed):gsub("\n.*", "")
    A.stats.spellModAddTriggerSpell[GREATER_HEAL] = nil
    A:TriggerUpdate()
    settle()
    emit(("priest: Greater Heal with an added triggered spell: %s; %s effects after its removal"):format(tostring(addedSpell), tostring(left)))
    if addedSpell ~= 22009 then emit("FAIL a triggered spell added to Greater Heal isn't calculated: " .. tostring(addedSpell)) end
    if left ~= 1 then emit("FAIL a triggered spell added to Greater Heal isn't removed again: " .. tostring(left)) end

    local differ, examples = 0, {}
    for id, v in pairs(runAll("priest checked")) do
        if base[id] and math.abs(base[id] - v) > 1e-6 then
            differ = differ + 1
            if #examples < 4 then examples[#examples + 1] = ("%s %.2f -> %.2f"):format(name(id), base[id], v) end
        end
    end
    if differ > 0 then emit(("FAIL %d spells differ after the priest checks: %s"):format(differ, table.concat(examples, ", "))) end
end

-- Shaman. Healing Stream Totem's heal is its totem aura's own value on Forever (the summon effect's base points
-- are the totem's health), and Restorative Totems modifies that aura; Fire Nova's damage is a spell only its
-- tooltip names; Lightning Overload adds the expected half-damage copy to Lightning Bolt and Chain Lightning;
-- the shaman's Riptide on the heal target (assumed in the settings) adds 25% to Chain Heal; the Improved
-- Stormstrike buff lets half the mana regeneration continue while casting.
if __CLASS == "SHAMAN" then
    -- A copy of the numbers: the addon recalculates a spell in place, so the tables themselves change later.
    local function fx(id, n)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { } end
        local e = cs.effects[n or 1] or { }
        return { avg = e.avg, after = e.avgAfterMitigation, ticks = e.ticks, crit = cs.critChance, hit = cs.hitChance, triggered = e.triggeredSpell }
    end
    local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-4 end
    local function baseOf(id, n)
        local info = A.spellInfo[id]
        local e = info and info.effects[n or 1]
        if not e then return nil, { } end
        return e.valueBase + e.valueRange / 2 + (math.min(60, info.maxLevel) - info.spellLevel) * (e.valuePerLevel or 0), e
    end
    local function talents(ranks)
        for i = #__TALENT_TREE, 1, -1 do
            __TALENT_RANKS[__TALENT_TREE[i].spellId] = nil
            __TALENT_TREE[i] = nil
        end
        for spellId, rank in pairs(ranks) do
            __TALENT_TREE[#__TALENT_TREE + 1] = { spellId = spellId, maxRanks = rank }
            __TALENT_RANKS[spellId] = rank
        end
        __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
        settle()
    end
    local function assume(spellId, stacks)
        SpellCalc_settings.assumedTargetAuras[spellId] = stacks
        A:UpdateAssumedTargetAuras()
        settle()
    end
    local STREAM, NOVA, NOVA_DAMAGE, BOLT, CHAIN_LIGHTNING, EARTH_SHOCK, CHAIN_HEAL, HEALING_WAVE = 10463, 408345, 408428, 15208, 10605, 10414, 10623, 25357
    local RESTORATIVE, TRIAL, OVERLOAD, RIPTIDE, STORMSTRIKE_REGEN = 16187, 16086, 408438, 1239243, 1238931

    local stream, wave = fx(STREAM), fx(HEALING_WAVE)
    local streamBase, streamData = baseOf(STREAM)
    talents({ [RESTORATIVE] = 5 })
    local streamTotems, waveTotems = fx(STREAM), fx(HEALING_WAVE)
    talents({})
    emit(("shaman: Healing Stream Totem %s x %s, %s with Restorative Totems 5/5"):format(tostring(stream.avg), tostring(stream.ticks), tostring(streamTotems.avg)))
    if streamBase ~= 11 or (streamData.coef or 0) <= 0 or stream.ticks ~= 150 or not near(stream.avg, 11 + streamData.coef * 700) then
        emit("FAIL Healing Stream Totem rank 5 doesn't heal for 11 plus spell power every 2 s")
    end
    if not near(streamTotems.avg, (stream.avg or 0) * 1.5) or not near(waveTotems.avg, wave.avg) then
        emit("FAIL Restorative Totems 5/5 doesn't add 50% to Healing Stream Totem only")
    end

    local nova, blast = fx(NOVA), fx(NOVA_DAMAGE)
    local blastBase, blastData = baseOf(NOVA_DAMAGE)
    talents({ [TRIAL] = 2 })
    local blastTrial = fx(NOVA_DAMAGE)
    talents({})
    emit(("shaman: Fire Nova %s, %s with Trial by Fire 2/2"):format(tostring(blast.avg), tostring(blastTrial.avg)))
    if nova.triggered ~= NOVA_DAMAGE or not blastBase or (blastData.coef or 0) <= 0 or not near(blast.avg, blastBase + blastData.coef * 400) then
        emit("FAIL Fire Nova doesn't show the damage named in its tooltip")
    end
    if not near(blastTrial.avg, (blast.avg or 0) * 1.2) then emit("FAIL Trial by Fire 2/2 doesn't add 20% to Fire Nova") end

    -- Lightning Overload 3/3: a 30% chance of a second spell for half the damage, which can miss
    local bolt, chain, shock = fx(BOLT), fx(CHAIN_LIGHTNING), fx(EARTH_SHOCK)
    talents({ [OVERLOAD] = 3 })
    local boltOverload, chainOverload, shockOverload = fx(BOLT), fx(CHAIN_LIGHTNING), fx(EARTH_SHOCK)
    talents({})
    emit(("shaman: Lightning Bolt %s per cast, %s with Lightning Overload 3/3"):format(tostring(bolt.after), tostring(boltOverload.after)))
    if not bolt.after or not near(boltOverload.after, bolt.after * (1 + 0.5 * 0.3 * bolt.hit / 100))
        or not near(chainOverload.after, (chain.after or 0) * (1 + 0.5 * 0.3 * chain.hit / 100)) or not near(boltOverload.avg, bolt.avg) then
        emit("FAIL Lightning Overload 3/3 doesn't add 30% of half a Lightning Bolt and Chain Lightning")
    end
    if not near(shockOverload.after, shock.after) then emit("FAIL Lightning Overload changes Earth Shock") end

    -- Elemental Focus: "a $s1% chance to enter a Clearcasting state" (10%; the aura's proc chance is 100 on
    -- Forever): a spell its Clearcasting aura covers saves 10% of its cost on average; a heal, Lightning Shield,
    -- Searing Totem, Magma Totem and Stormstrike nothing.
    local function costs(id)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return {} end
        return { cost = cs.effectiveCost, baseCost = cs.baseCost }
    end
    local uncovered = { HEALING_WAVE, 10432, 10438, 10587, 17364 }
    local boltCost, shockCost = costs(BOLT), costs(EARTH_SHOCK)
    local uncoveredCost = {}
    for _, id in ipairs(uncovered) do uncoveredCost[id] = costs(id) end
    talents({ [16164] = 1 })
    local boltFocus, shockFocus = costs(BOLT), costs(EARTH_SHOCK)
    local focusChance = A.stats.spellModClearCastChance[BOLT] and A.stats.spellModClearCastChance[BOLT].val
    local discounted = {}
    for _, id in ipairs(uncovered) do
        local focus = costs(id)
        if not uncoveredCost[id].cost or not near(focus.cost, uncoveredCost[id].cost) then discounted[#discounted + 1] = name(id) end
    end
    talents({})
    emit(("shaman: Lightning Bolt effective cost %s, %s with Elemental Focus (%s%%)"):format(tostring(boltCost.cost), tostring(boltFocus.cost), tostring(focusChance)))
    if focusChance ~= 10 or not boltCost.baseCost or not near(boltFocus.cost, boltCost.cost - 0.1 * boltCost.baseCost)
        or not shockCost.baseCost or not near(shockFocus.cost, shockCost.cost - 0.1 * shockCost.baseCost) then
        emit("FAIL Elemental Focus doesn't save 10% of the cost of Lightning Bolt and Earth Shock")
    end
    if #discounted > 0 then emit("FAIL Elemental Focus lowers the cost of spells its Clearcasting doesn't cover: " .. table.concat(discounted, ", ")) end

    -- The shaman's Riptide on the heal target
    local chainHeal = fx(CHAIN_HEAL)
    assume(RIPTIDE, 1)
    local chainHealRiptide, waveRiptide = fx(CHAIN_HEAL), fx(HEALING_WAVE)
    assume(RIPTIDE, nil)
    emit(("shaman: Chain Heal %s, %s on a target with the shaman's Riptide"):format(tostring(chainHeal.avg), tostring(chainHealRiptide.avg)))
    -- 50% is the client's hotfix; the table export had 25%.
    if not chainHeal.avg or not near(chainHealRiptide.avg, chainHeal.avg * 1.5) or not near(waveRiptide.avg, wave.avg) then
        emit("FAIL Riptide on the target doesn't add 50% to Chain Heal only")
    end

    -- Improved Stormstrike's buff: half the mana regeneration while casting
    local castingBefore = A.stats.manaRegCasting
    __AURAS.player = { { name = __SPELL_NAMES[STORMSTRIKE_REGEN], spellId = STORMSTRIKE_REGEN, applications = 1, sourceUnit = "player",
        auraInstanceID = 903, duration = 15, expirationTime = 0, isHelpful = true } }
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    local castingBuff, regen = A.stats.manaRegCasting, A.stats.manaRegBase
    __AURAS.player = {}
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    emit(("shaman: mana regeneration while casting %s, %s with the Improved Stormstrike buff (%s when not casting)"):format(
        tostring(castingBefore), tostring(castingBuff), tostring(regen)))
    if regen <= 0 or not near(castingBuff, castingBefore + regen * 0.5) or not near(A.stats.manaRegCasting, castingBefore) then
        emit("FAIL the Improved Stormstrike buff doesn't let 50% of the mana regeneration continue while casting")
    end

    -- Lightning Mastery's buff only shortens Lightning Bolt's cast time, which comes from the game: the numbers follow it.
    do
        local getInfo, buffed = C_Spell.GetSpellInfo, false
        C_Spell.GetSpellInfo = function(...)
            local info = getInfo(...)
            if info and buffed and info.spellID == BOLT then info.castTime = 1600 end
            return info
        end
        local function castOf() local status, cs = checkSpell(BOLT); return status == "ok" and cs.effCastTime or nil end
        local before = castOf()
        local function buff(on)
            buffed = on
            __AURAS.player = on and { { name = __SPELL_NAMES[16166] or "Lightning Mastery", spellId = 16166, applications = 0, sourceUnit = "player",
                auraInstanceID = 904, duration = 15, expirationTime = 0, isHelpful = true } } or {}
            __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
            settle()
        end
        buff(true)
        local during = castOf()
        buff(false)
        local after = castOf()
        C_Spell.GetSpellInfo = getInfo
        emit(("shaman: Lightning Bolt cast time %s, %s with Lightning Mastery (1.6 from the game), %s after it"):format(tostring(before), tostring(during), tostring(after)))
        if not near(during, 1.6) or not near(after, before) then emit("FAIL Lightning Bolt's cast time doesn't follow the Lightning Mastery buff") end
    end

    -- Maelstrom Weapon's buff adds the talent rank's damage per application to Lightning Bolt (3% per rank), not
    -- the 15% of 5/5 the buff spell carries; also when the talent changes while the buff is up.
    do
        local MW_TALENT, MW_BUFF = 408498, 408505
        local function stacks(n)
            __AURAS.player = n > 0 and { { name = __SPELL_NAMES[MW_BUFF] or "Maelstrom Weapon", spellId = MW_BUFF, applications = n,
                sourceUnit = "player", auraInstanceID = 905, duration = 30, expirationTime = 0, isHelpful = true } } or {}
            __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
            settle()
        end
        talents({ [MW_TALENT] = 1 })
        local plain = fx(BOLT)
        stacks(5)
        local rank1 = fx(BOLT)
        talents({ [MW_TALENT] = 5 })
        local rank5 = fx(BOLT)
        stacks(2)
        local rank5Two = fx(BOLT)
        stacks(0)
        talents({})
        emit(("shaman: Lightning Bolt %s, %s with 5 applications of Maelstrom Weapon at 1/5, %s at 5/5, %s with 2 at 5/5"):format(
            tostring(plain.avg), tostring(rank1.avg), tostring(rank5.avg), tostring(rank5Two.avg)))
        if not plain.avg or not near(rank1.avg, plain.avg * 1.15) or not near(rank5.avg, plain.avg * 1.75) or not near(rank5Two.avg, plain.avg * 1.3) then
            emit("FAIL Maelstrom Weapon's buff doesn't add 3% per talent rank and application to Lightning Bolt")
        end
    end

    -- Dual wield with a lower off-hand weapon skill (a mace at 300, an axe at 285): Attack's Offhand part shows
    -- the off-hand's own hit chance.
    do
        local unitDamage = UnitDamage
        local function dualWield(on)
            if on then
                __WEAPONS[90003] = { subclass = Enum.ItemWeaponSubclass.Mace1H, low = 50, high = 90, speed = 2.6 }
                __WEAPONS[90004] = { subclass = Enum.ItemWeaponSubclass.Axe1H, low = 40, high = 70, speed = 2.0 }
                __SKILL_RANKS[44] = 285 -- one-handed axes
                UnitDamage = function() return 100, 150, 50, 80, 0, 0, 1 end
            else
                __SKILL_RANKS[44] = nil
                UnitDamage = unitDamage
            end
            __INVENTORY[16], __INVENTORY[17] = on and 90003 or nil, on and 90004 or nil
            __FireEvent("UNIT_INVENTORY_CHANGED", "player")
            __FireEvent("UNIT_DAMAGE", "player")
            settle()
        end
        dualWield(true)
        local status, cs = checkSpell(6603)
        local ohd = status == "ok" and cs.effects[1].offhandAttack or nil
        local mhHit, ohHit = status == "ok" and cs.hitChance or nil, ohd and ohd.hitChance or nil
        tooltipFor(6603)
        local offhandHit
        local afterOffhand = false
        for _, l in ipairs(GameTooltip.__lines) do
            local plain = l:gsub("|c%x%x%x%x%x%x%x%x", "")
            if plain:find("^Offhand:") then afterOffhand = true end
            if afterOffhand and not offhandHit then offhandHit = plain:match("^Hit chance: (.*)") end
        end
        dualWield(false)
        local expected = ohd and A.SCTooltip:FormatNoTrailing0("%.2f%%", ohd.hitChance) .. A.SCTooltip:FormatNoTrailing0(" (%.2f%% + %.2f%%)", ohd.hitChanceBase, ohd.hitChanceBonus)
        emit(("shaman: dual wield hit chance %s main hand, %s off hand; the tooltip's Offhand part says %s"):format(tostring(mhHit), tostring(ohHit), tostring(offhandHit)))
        if not mhHit or not ohHit or mhHit == ohHit then emit("FAIL dual wield with a lower off-hand skill doesn't lower the off-hand's hit chance")
        elseif offhandHit ~= expected then emit(("FAIL the Offhand part of Attack shows %s, not the off-hand's hit chance %s"):format(tostring(offhandHit), tostring(expected))) end
    end

    local differ, examples = 0, {}
    for id, v in pairs(runAll("shaman checked")) do
        if base[id] and math.abs(base[id] - v) > 1e-6 then
            differ = differ + 1
            if #examples < 4 then examples[#examples + 1] = ("%s %.2f -> %.2f"):format(name(id), base[id], v) end
        end
    end
    if differ > 0 then emit(("FAIL %d spells differ after the shaman checks: %s"):format(differ, table.concat(examples, ", "))) end
end

-- Warlock. Health Funnel's periodic damage is its health cost, not a second effect; Life Tap shows the mana it
-- gives (base value plus Spirit, more with Improved Life Tap). Bonuses that depend on the target are assumed in
-- the settings: Incinerate against a target with Immolate, Decimation below 35% health, Soul Siphon per own
-- periodic effect, Improved Shadow Bolt's debuff. Buffs and debuffs with one spell for every talent rank take
-- their value from the talent: Shadow Vulnerability, Master Demonologist, Shadow and Flame, Soul Harvest.
if __CLASS == "WARLOCK" then
    -- A copy of the numbers: the addon recalculates a spell in place, so the tables themselves change later.
    local function fx(id, n)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { } end
        local e = cs.effects[n or 1] or { }
        return { avg = e.avg, ticks = e.ticks, crit = cs.critChance, effects = #cs.effects }
    end
    local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-4 end
    local function talents(ranks)
        for i = #__TALENT_TREE, 1, -1 do
            __TALENT_RANKS[__TALENT_TREE[i].spellId] = nil
            __TALENT_TREE[i] = nil
        end
        for spellId, rank in pairs(ranks) do
            __TALENT_TREE[#__TALENT_TREE + 1] = { spellId = spellId, maxRanks = rank }
            __TALENT_RANKS[spellId] = rank
        end
        __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
        settle()
    end
    local function assume(spellId, stacks)
        SpellCalc_settings.assumedTargetAuras[spellId] = stacks
        A:UpdateAssumedTargetAuras()
        settle()
    end
    local function buff(spellId)
        __AURAS.player = spellId and { { name = __SPELL_NAMES[spellId], spellId = spellId, applications = 1, sourceUnit = "player",
            auraInstanceID = 904, duration = 15, expirationTime = 0, isHelpful = true } } or {}
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        settle()
    end
    local FUNNEL, LIFE_TAP, INCINERATE, SHADOW_BOLT, SEARING_PAIN, SOUL_FIRE, DRAIN_LIFE, CORRUPTION, IMMOLATE, AGONY = 11695, 11689, 1293813, 25307, 17923, 17924, 11700, 25311, 25309, 11713
    local IMPROVED_TAP, DECIMATION, SOUL_SIPHON, IMPROVED_BOLT, VULNERABILITY, DEMONOLOGIST, SHADOW_AND_FLAME, SOUL_HARVEST = 18182, 440870, 17804, 17793, 17794, 23785, 426316, 437032
    local DEMONOLOGIST_SHADOW, DEMONOLOGIST_FIRE, FLAME_SHADOW, HARVEST_BUFF, AMPLIFY = 23761, 23759, 1293816, 1242853, 18288

    local funnel = fx(FUNNEL)
    emit(("warlock: Health Funnel heals %s x %s, %s effect"):format(tostring(funnel.avg), tostring(funnel.ticks), tostring(funnel.effects)))
    -- 191.25 per tick at rank 7 is the client's hotfix; the table export had 153.
    if funnel.effects ~= 1 or not near(funnel.avg, 191.25) then emit("FAIL Health Funnel shows its health cost as a second effect") end

    local tap = fx(LIFE_TAP)
    local spirit = A.stats.spirit or 0
    talents({ [IMPROVED_TAP] = 2 })
    local tapImproved = fx(LIFE_TAP)
    talents({})
    emit(("warlock: Life Tap gives %s mana with %s Spirit, %s with Improved Life Tap 2/2"):format(tostring(tap.avg), tostring(spirit), tostring(tapImproved.avg)))
    if spirit <= 0 or not near(tap.avg, 420 + 4 + spirit) then emit("FAIL Life Tap rank 6 doesn't give 424 mana plus Spirit at level 60") end
    if not near(tapImproved.avg, (tap.avg or 0) * 1.2) then emit("FAIL Improved Life Tap 2/2 doesn't add 20% to Life Tap") end

    -- Demonheart Raiment, 5 pieces: "Your Life Tap generates 20% more Mana at no additional Health cost."
    local function wear(...)
        __INVENTORY = { ... }
        __FireEvent("UNIT_INVENTORY_CHANGED", "player")
        settle()
        return fx(LIFE_TAP)
    end
    local tapFour, tapFive = wear(280887, 280882, 280883, nil, 280888), wear(280887, 280882, 280883, nil, 280888, 280886)
    local tapNone = wear()
    emit(("warlock: Life Tap with 4 / 5 pieces of Demonheart Raiment %s / %s, without %s"):format(tostring(tapFour.avg), tostring(tapFive.avg), tostring(tapNone.avg)))
    if not near(tapFour.avg, tap.avg) or not near(tapFive.avg, (tap.avg or 0) * 1.2) or not near(tapNone.avg, tap.avg) then
        emit("FAIL 5 pieces of Demonheart Raiment don't add 20% to Life Tap")
    end

    -- Incinerate against a target with the warlock's Immolate
    local incinerate, bolt, pain, soulFire = fx(INCINERATE), fx(SHADOW_BOLT), fx(SEARING_PAIN), fx(SOUL_FIRE)
    assume(IMMOLATE, 1)
    local incinerateImmolate, boltImmolate = fx(INCINERATE), fx(SHADOW_BOLT)
    assume(IMMOLATE, nil)
    emit(("warlock: Incinerate %s, %s against a target with Immolate"):format(tostring(incinerate.avg), tostring(incinerateImmolate.avg)))
    if A.spellInfo[INCINERATE].immolateDamagePct ~= 25 or not incinerate.avg or not near(incinerateImmolate.avg, incinerate.avg * 1.25)
        or not near(boltImmolate.avg, bolt.avg) then
        emit("FAIL Incinerate doesn't deal 25% more damage to a target with Immolate, or Shadow Bolt does")
    end

    -- Decimation 2/2: only below 35% health
    talents({ [DECIMATION] = 2 })
    local boltTalent = fx(SHADOW_BOLT)
    assume(DECIMATION, 1)
    local boltLow, painLow, soulFireLow = fx(SHADOW_BOLT), fx(SEARING_PAIN), fx(SOUL_FIRE)
    talents({})
    local boltLowNoTalent = fx(SHADOW_BOLT)
    assume(DECIMATION, nil)
    emit(("warlock: Shadow Bolt %s, %s with Decimation 2/2 below 35%% health"):format(tostring(bolt.avg), tostring(boltLow.avg)))
    if not near(boltTalent.avg, bolt.avg) or not near(boltLowNoTalent.avg, bolt.avg) then emit("FAIL Decimation changes Shadow Bolt without a target at low health, or without the talent") end
    if not near(boltLow.avg, (bolt.avg or 0) * 1.06) or not near(painLow.avg, (pain.avg or 0) * 1.06) or not near(soulFireLow.avg, soulFire.avg) then
        emit("FAIL Decimation 2/2 doesn't add 6% to Shadow Bolt and Searing Pain only, below 35% health")
    end

    -- Soul Siphon 3/3 with the warlock's periodic effects on the target
    local drain, corruption = fx(DRAIN_LIFE), fx(CORRUPTION)
    talents({ [SOUL_SIPHON] = 3 })
    local drainTalent = fx(DRAIN_LIFE)
    assume(SOUL_SIPHON, 3)
    local drainThree, corruptionThree = fx(DRAIN_LIFE), fx(CORRUPTION)
    assume(SOUL_SIPHON, 1)
    local drainOne = fx(DRAIN_LIFE)
    assume(SOUL_SIPHON, nil)
    talents({})
    emit(("warlock: Drain Life %s, %s with Soul Siphon 3/3 and 3 own effects on the target, %s with 1"):format(tostring(drain.avg), tostring(drainThree.avg), tostring(drainOne.avg)))
    if not drain.avg or not near(drainThree.avg, drain.avg * 1.36) or not near(drainOne.avg, drain.avg * 1.12) or not near(drainTalent.avg, drain.avg)
        or not near(corruptionThree.avg, corruption.avg) then
        emit("FAIL Soul Siphon 3/3 doesn't add 12% per own effect on the target to Drain Life only")
    end

    -- Improved Shadow Bolt's debuff: the talent's rank is its value
    local immolate = fx(IMMOLATE)
    assume(VULNERABILITY, 1)
    local boltNoTalent = fx(SHADOW_BOLT)
    talents({ [IMPROVED_BOLT] = 2 })
    local boltTwo = fx(SHADOW_BOLT)
    talents({ [IMPROVED_BOLT] = 5 })
    local boltFive, immolateFive = fx(SHADOW_BOLT), fx(IMMOLATE)
    assume(VULNERABILITY, nil)
    local boltFiveOff = fx(SHADOW_BOLT)
    talents({})
    emit(("warlock: Shadow Bolt against Shadow Vulnerability: %s with Improved Shadow Bolt 2/5, %s with 5/5"):format(tostring(boltTwo.avg), tostring(boltFive.avg)))
    if not near(boltTwo.avg, (bolt.avg or 0) * 1.08) or not near(boltFive.avg, (bolt.avg or 0) * 1.20) then
        emit("FAIL Shadow Vulnerability doesn't add the 4% per rank of Improved Shadow Bolt")
    end
    if not near(boltNoTalent.avg, bolt.avg) or not near(boltFiveOff.avg, bolt.avg) or not near(immolateFive.avg, immolate.avg) then
        emit("FAIL Shadow Vulnerability applies without the talent or the debuff, or to Fire damage")
    end

    -- Master Demonologist and Shadow and Flame: the buffs' value is the talent's rank. They raise all damage of the
    -- school, item spells without a class mask (Dense Dynamite) too, and follow a talent change while they are up.
    local DYNAMITE = 23063
    local dynamite = fx(DYNAMITE)
    talents({ [DEMONOLOGIST] = 3, [SHADOW_AND_FLAME] = 2 })
    buff(DEMONOLOGIST_SHADOW)
    local boltDemon, immolateDemon = fx(SHADOW_BOLT), fx(IMMOLATE)
    buff(DEMONOLOGIST_FIRE)
    local immolateImp, boltImp, dynamiteImp = fx(IMMOLATE), fx(SHADOW_BOLT), fx(DYNAMITE)
    talents({ [DEMONOLOGIST] = 5 })
    local dynamiteImpFive = fx(DYNAMITE)
    talents({ [DEMONOLOGIST] = 3, [SHADOW_AND_FLAME] = 2 })
    buff(FLAME_SHADOW)
    local boltFlame = fx(SHADOW_BOLT)
    talents({})
    local boltFlameNoTalent = fx(SHADOW_BOLT)
    buff(nil)
    emit(("warlock: Dense Dynamite %s, %s with Master Demonologist 3/5 and an Imp, %s with 5/5"):format(tostring(dynamite.avg),
        tostring(dynamiteImp.avg), tostring(dynamiteImpFive.avg)))
    if not dynamite.avg or not near(dynamiteImp.avg, dynamite.avg * 1.06) or not near(dynamiteImpFive.avg, dynamite.avg * 1.10) then
        emit("FAIL Master Demonologist with an Imp doesn't raise the Fire damage of item spells, or doesn't follow the talent's rank")
    end
    emit(("warlock: Shadow Bolt %s with Master Demonologist 3/5 and a Succubus, %s with Shadow and Flame 2/5 after Conflagrate"):format(
        tostring(boltDemon.avg), tostring(boltFlame.avg)))
    if not near(boltDemon.avg, (bolt.avg or 0) * 1.06) or not near(immolateDemon.avg, immolate.avg)
        or not near(immolateImp.avg, (immolate.avg or 0) * 1.06) or not near(boltImp.avg, bolt.avg) then
        emit("FAIL Master Demonologist 3/5 doesn't add 6% Shadow damage with a Succubus and 6% Fire damage with an Imp")
    end
    if not near(boltFlame.avg, (bolt.avg or 0) * 1.08) or not near(boltFlameNoTalent.avg, (bolt.avg or 0) * 1.10) then
        emit("FAIL Shadow and Flame 2/5 doesn't add 8% Shadow damage (10% from the aura data when the talent is unknown)")
    end

    -- Soul Harvest's buff and Amplify Curse
    local castingBefore = A.stats.manaRegCasting
    talents({ [SOUL_HARVEST] = 1 })
    buff(HARVEST_BUFF)
    local castingHarvest, regen = A.stats.manaRegCasting, A.stats.manaRegBase
    buff(nil)
    talents({})
    local agony = fx(AGONY)
    buff(AMPLIFY)
    local agonyAmplified, corruptionAmplified = fx(AGONY), fx(CORRUPTION)
    buff(nil)
    emit(("warlock: mana regeneration while casting %s with Soul Harvest 1/2's buff (%s when not casting); Bane of Agony %s, %s with Amplify Curse"):format(
        tostring(castingHarvest), tostring(regen), tostring(agony.avg), tostring(agonyAmplified.avg)))
    if regen <= 0 or not near(castingHarvest, castingBefore + regen * 0.5) or not near(A.stats.manaRegCasting, castingBefore) then
        emit("FAIL Soul Harvest 1/2's buff doesn't let 50% of the mana regeneration continue while casting")
    end
    if not agony.avg or not near(agonyAmplified.avg, agony.avg * 1.5) or not near(corruptionAmplified.avg, corruption.avg) then
        emit("FAIL Amplify Curse doesn't add 50% to Bane of Agony only")
    end

    -- Curse of Recklessness: the learnable rank 4 (11717, 505 armor), not the unlearnable spell of the same name and
    -- level with the old attack power part and 640 armor (1225841)
    local recklessness
    for _, entry in ipairs(A.assumableTargetAuras or {}) do
        if entry.spellId == 11717 or entry.spellId == 1225841 then recklessness = entry.spellId end
    end
    local recklessnessEffect = A.aurasTarget[11717] and A.aurasTarget[11717][1] or {}
    emit(("warlock: assumed Curse of Recklessness [%s] reduces armor by %s"):format(tostring(recklessness), tostring(recklessnessEffect.value)))
    if recklessness ~= 11717 or recklessnessEffect.value ~= 505 then emit("FAIL the assumed Curse of Recklessness isn't rank 4's 505 armor") end

    for spellId, label in pairs({ [SOUL_SIPHON] = "Your Corruption, Siphon Life and Bane of Agony on the target", [DECIMATION] = "Target below 35% health" }) do
        local option
        for _, group in pairs(A.AssumedTargetAuraSettings()) do
            if type(group) == "table" and group.type == "group" and group.args["aura" .. spellId] then option = group.args["aura" .. spellId].name end
        end
        if type(option) ~= "string" or not option:find(label, 1, true) then
            emit(("FAIL the target state \"%s\" isn't offered under that name: %s"):format(label, tostring(option)))
        end
    end

    local differ, examples = 0, {}
    for id, v in pairs(runAll("warlock checked")) do
        if base[id] and math.abs(base[id] - v) > 1e-6 then
            differ = differ + 1
            if #examples < 4 then examples[#examples + 1] = ("%s %.2f -> %.2f"):format(name(id), base[id], v) end
        end
    end
    if differ > 0 then emit(("FAIL %d spells differ after the warlock checks: %s"):format(differ, table.concat(examples, ", "))) end
end

-- Outleveled ranks. Forever's data has the full spell power coefficient on every rank, and the client cuts the
-- bonus of a rank the player has outleveled: (32 + the rank's max level - player level) / 20, between 10% and
-- 100%. The druid cases are the beta's tooltip measurements at levels 18 to 30; Healing Touch rank 1 has a max
-- level 4 above the level it is learned at, not 5, and measured 5 points lower than the other ranks. The priest
-- cases are level 60, and the readings from the game: Renew rank 1 was 838 in the addon and 133 in the game's
-- tooltip, on a priest in the high 50s.
if #spellIds > 0 then
    local function setLevel(level)
        __PLAYER_LEVEL = level
        __FireEvent("PLAYER_LEVEL_UP", level)
        settle()
    end
    local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-4 end
    ---The share of its spell power bonus an effect keeps, taken from the calculated coefficient.
    local function shareOf(id, n)
        local status, cs = checkSpell(id)
        local data = A.spellInfo[id] and A.spellInfo[id].effects[n or 1]
        if status ~= "ok" or not data or data.coef <= 0 then return nil end
        local e = cs.effects[n or 1]
        return e.effectiveSpCoef / (data.coef * e.modBonus), e
    end
    local function cutRanks()
        local cut = 0
        for _, id in ipairs(spellIds) do
            local status, cs = checkSpell(id)
            if status == "ok" then
                for _, e in ipairs(cs.effects) do
                    if e.lowRankShare and e.lowRankShare < 1 then cut = cut + 1 break end
                end
            end
        end
        return cut
    end

    local at60 = cutRanks()
    setLevel(1)
    local at1 = cutRanks()
    -- Below a spell's level its per-level part is 0, not negative: Scroll of Cryoblast (spell level 16, 43-57 plus
    -- 8 per level above it)
    local cryoStatus, cryo = checkSpell(440212)
    local cryoMin, cryoMax = cryoStatus == "ok" and cryo.effects[1].min, cryoStatus == "ok" and cryo.effects[1].max
    setLevel(60)
    emit(("low levels: Scroll of Cryoblast deals %s-%s at level 1"):format(tostring(cryoMin), tostring(cryoMax)))
    if not near(cryoMin, 43) or not near(cryoMax, 57) then emit("FAIL Scroll of Cryoblast doesn't deal its base 43-57 below its spell level") end
    emit(("low ranks: %d spells get less from spell power at level 60, %d at level 1"):format(at60, at1))
    if at60 == 0 then emit("FAIL no rank gets less from spell power at level 60") end
    if at1 ~= 0 then emit("FAIL " .. at1 .. " ranks get less from spell power at level 1") end

    -- { spell, max level in the data, { level, share kept, ... } }
    local CASES = {
        DRUID = {
            { 5185, 5, { 18, 0.95, 20, 0.85, 25, 0.60, 30, 0.35 } }, -- Healing Touch rank 1 (learned at 1)
            { 774, 9, { 21, 1, 22, 0.95, 26, 0.75, 30, 0.55 } }, -- Rejuvenation rank 1 (learned at 4)
            { 5186, 13, { 25, 1, 26, 0.95, 30, 0.75 } }, -- Healing Touch rank 2 (learned at 8)
            { 1058, 15, { 27, 1, 28, 0.95, 30, 0.85 } }, -- Rejuvenation rank 2 (learned at 10)
            { 8936, 17, { 29, 1, 30, 0.95 } }, -- Regrowth rank 1 (learned at 12)
            { 5188, 25, { 60, 0.10 } }, -- Healing Touch rank 4 (learned at 20): the floor
        },
        PRIEST = {
            { 139, 13, { 42, 0.15, 43, 0.10, 60, 0.10 } }, -- Renew rank 1
            { 2050, 3, { 60, 0.10 } }, -- Lesser Heal rank 1
            { 9473, 37, { 60, 0.45 } }, -- Flash Heal rank 3
            { 9474, 43, { 60, 0.75 } }, -- Flash Heal rank 4
            { 10915, 49, { 60, 1 } }, -- Flash Heal rank 5
            { 25315, 65, { 60, 1 } }, -- Renew rank 10
            { 585, 6, { 60, 0.10 } }, -- Smite rank 1: damage is cut the same way
        },
    }
    for _, case in ipairs(CASES[__CLASS] or {}) do
        local id, maxLevel, levels = case[1], case[2], case[3]
        local info = A.spellInfo[id]
        if not info or info.maxLevel ~= maxLevel then
            emit(("FAIL %s [%d] has max level %s in the data, expected %d"):format(name(id), id, tostring(info and info.maxLevel), maxLevel))
        else
            local got = {}
            for i = 1, #levels, 2 do
                setLevel(levels[i])
                local share, e = shareOf(id)
                got[#got + 1] = ("%d: %s"):format(levels[i], share and ("%.0f%%"):format(share * 100) or "none")
                if not near(share, levels[i + 1]) or not near(e.lowRankShare, levels[i + 1]) then
                    emit(("FAIL %s keeps %s of its spell power bonus at level %d, expected %.0f%%"):format(name(id),
                        share and ("%.0f%%"):format(share * 100) or "nothing calculated", levels[i], levels[i + 1] * 100))
                end
            end
            emit(("low ranks: %s keeps %s"):format(name(id), table.concat(got, ", ")))
        end
    end
    setLevel(60)

    if __CLASS == "PRIEST" then
        -- The numbers: Renew rank 1 ticks for 9 plus a tenth of its 20% of 700 healing power, rank 10 for all of it.
        local status1, renew1 = checkSpell(139)
        local low = status1 == "ok" and renew1.effects[1] or {}
        local lowAvg, lowTicks = low.avg, low.ticks
        tooltipFor(139)
        local lowLines = table.concat(GameTooltip.__lines, " / ")
        local status10, renew10 = checkSpell(25315)
        local top = status10 == "ok" and renew10.effects[1] or {}
        tooltipFor(25315)
        local topLines = table.concat(GameTooltip.__lines, " / ")
        emit(("low ranks: Renew rank 1 heals %s x %s, rank 10 %s x %s with %s healing power"):format(tostring(lowAvg), tostring(lowTicks),
            tostring(top.avg), tostring(top.ticks), tostring(A.stats.spellHealing)))
        if not near(lowAvg, 9 + A.spellInfo[139].effects[1].coef * 0.1 * 700) or lowTicks ~= 5 then
            emit("FAIL Renew rank 1 doesn't tick for 9 plus 10% of its spell power bonus at level 60")
        end
        if not near(top.avg, 166 + A.spellInfo[25315].effects[1].coef * 700) then
            emit("FAIL Renew rank 10 doesn't tick for 166 plus its whole spell power bonus")
        end
        if not lowLines:find("Low rank", 1, true) or not lowLines:find("10% of the spell power bonus", 1, true) then emit("FAIL Renew rank 1's tooltip doesn't say it keeps 10% of the bonus: " .. lowLines) end
        if topLines:find("Low rank", 1, true) then emit("FAIL Renew rank 10's tooltip has a low rank line") end

        -- The readings from the game: a priest whose highest Renew is rank 9, with 653 healing power, Spiritual
        -- Healing 3/3 (10%), Improved Renew 1/3 (5%) and Twin Disciplines 5/5 (5%). The game's tooltip says 133
        -- for rank 1 and 1604 for rank 9 (it rounds down). All three are percentage modifiers of periodic
        -- effects and multiply: 1.10 * 1.05 * 1.05. Their sum, 20%, gives 132 and 1588.
        local function talents(ranks)
            for i = #__TALENT_TREE, 1, -1 do
                __TALENT_RANKS[__TALENT_TREE[i].spellId] = nil
                __TALENT_TREE[i] = nil
            end
            for spellId, rank in pairs(ranks) do
                __TALENT_TREE[#__TALENT_TREE + 1] = { spellId = spellId, maxRanks = rank }
                __TALENT_RANKS[spellId] = rank
            end
            __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
            settle()
        end
        local function healingPower(value)
            __SPELL_HEALING = value
            __FireEvent("PLAYER_DAMAGE_DONE_MODS", "player")
            settle()
        end
        local function total(id)
            local status, cs = checkSpell(id)
            if status ~= "ok" then return nil end
            return cs.effects[1].avg * cs.effects[1].ticks
        end
        setLevel(58)
        healingPower(653)
        talents({ [14898] = 3, [14908] = 1, [1225132] = 5 })
        local read1, read9 = total(139), total(10929)
        talents({})
        healingPower(700)
        setLevel(60)
        emit(("low ranks: with 653 healing power and 10%% + 5%% + 5%% from talents Renew rank 1 heals %s and rank 9 %s"):format(
            read1 and ("%.2f"):format(read1) or "nothing", read9 and ("%.2f"):format(read9) or "nothing"))
        local mult = 1.10 * 1.05 * 1.05
        if not read1 or math.abs(read1 - (45 + 65.3) * mult) > 1e-3 or math.floor(read1) ~= 133 then
            emit("FAIL Renew rank 1 isn't the 133 the game shows with 653 healing power and those talents")
        end
        if not read9 or math.abs(read9 - (670 + 653) * mult) > 1e-3 or math.floor(read9) ~= 1604 then
            emit("FAIL Renew rank 9 isn't the 1604 the game shows with 653 healing power and those talents")
        end
    end

    local differ, examples = 0, {}
    for id, v in pairs(runAll("low ranks checked")) do
        if base[id] and math.abs(base[id] - v) > 1e-6 then
            differ = differ + 1
            if #examples < 4 then examples[#examples + 1] = ("%s %.2f -> %.2f"):format(name(id), base[id], v) end
        end
    end
    if differ > 0 then emit(("FAIL %d spells differ after the low rank checks: %s"):format(differ, table.concat(examples, ", "))) end
end

-- Weapon skill: the skill line of the weapon in the main hand (two-handed maces at 295 here), unarmed without
-- one, and a druid's feral skill line in cat form, whatever the weapon.
do
    __WEAPONS[90011] = { subclass = Enum.ItemWeaponSubclass.Mace2H, low = 100, high = 150, speed = 3.0 }
    __SKILL_RANKS[160], __SKILL_RANKS[3014] = 295, 310
    local unarmed = A.stats.attack.mainhand
    __INVENTORY[16] = 90011
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    settle()
    local mace = A.stats.attack.mainhand
    local feral, stance = "-", "-"
    if __CLASS == "DRUID" then
        __FORMS, __FORM = { 5487, 783, 768 }, 3 -- bear, travel and cat form
        __FireEvent("UPDATE_SHAPESHIFT_FORM")
        settle()
        feral, stance = A.stats.attack.mainhand, A.GetCurrentStance()
        __FORMS, __FORM = {}, 0
        __FireEvent("UPDATE_SHAPESHIFT_FORM")
        settle()
    end
    __INVENTORY[16] = nil
    __SKILL_RANKS[160], __SKILL_RANKS[3014] = nil, nil
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    settle()
    emit(("weapon skill: %s unarmed, %s with a two-handed mace (295), %s in cat form (310)"):format(tostring(unarmed), tostring(mace), tostring(feral)))
    if unarmed ~= 300 or mace ~= 295 or A.stats.attack.mainhand ~= 300 then emit("FAIL the weapon skill isn't the skill line of the weapon in the main hand") end
    if __CLASS == "DRUID" and (feral ~= 310 or stance ~= A.CONST.STANCE_MASK.CAT or A.GetCurrentStance() ~= 0) then
        emit("FAIL cat form doesn't give the feral weapon skill and the cat stance")
    end
end

-- Regeneration while casting that covers the whole cost: the effective cost is 0, never negative.
do
    local manaRegen = GetManaRegen
    GetManaRegen = function() return 1000, 1000 end
    A:UpdateManaRegen()
    settle()
    local shown, negative, example = 0, 0, nil
    for _, id in ipairs(spellIds) do
        local status, cs = checkSpell(id)
        if status == "ok" and cs.effectiveCost < -1 then negative = negative + 1 end
        if status == "ok" and cs.baseCost > 0 then
            tooltipFor(id)
            for _, l in ipairs(GameTooltip.__lines) do
                if l:find("Effective cost", 1, true) then
                    shown = shown + 1
                    if l:find("-", 1, true) then negative, example = negative + 1, example or (name(id) .. ": " .. l) end
                end
            end
        end
    end
    GetManaRegen = manaRegen
    A:UpdateManaRegen()
    settle()
    emit(("free casts: %d effective cost lines with 1000 mana per second while casting, %d negative"):format(shown, negative))
    if shown == 0 or negative > 0 then emit("FAIL a cost the regeneration covers isn't an effective cost of 0: " .. tostring(example)) end
end

-- Settings > Calculation > Effective Mana Pool: every choice adds its mana to the pool the casts until out of mana
-- come from (a rune 1200, a potion its own amount, Innervate the regeneration it gives); none adds nothing.
do
    local registry = LibStub("AceConfigRegistry-3.0")
    local okOptions, options = pcall(registry.GetOptionsTable, registry, ADDON, "dialog", "AceConfigDialog-3.0")
    local poolArgs = okOptions and options.args.calcGroup.args.effManaGroup.args
    local probe = sampleIds[1]
    local function casts()
        A:TriggerUpdate()
        settle()
        local status, cs = checkSpell(probe)
        return status == "ok" and cs.castingData.castsToOom or nil
    end
    local manaMax, baseCasts = A.stats.manaMax, casts()
    local wrong = {}
    local function expect(what, more)
        local pool, n = A:GetEffectiveManaPool(), casts()
        if not (pool > manaMax) or (more and pool ~= manaMax + more) or not (n and baseCasts and n > baseCasts) then
            wrong[#wrong + 1] = ("%s: pool %s, %s casts"):format(what, tostring(pool), tostring(n))
        end
    end
    SpellCalc_settings.calcEffManaRune = true
    expect("rune", 1200)
    SpellCalc_settings.calcEffManaRune = false
    SpellCalc_settings.calcEffManaInnervate = true
    expect("Innervate")
    SpellCalc_settings.calcEffManaInnervate = false
    local choices = {}
    for value in pairs(poolArgs and poolArgs.calcEffManaPotionTypeNew.values or {}) do choices[#choices + 1] = value end
    table.sort(choices)
    for _, value in ipairs(choices) do
        SpellCalc_settings.calcEffManaPotionTypeNew = value
        if value == "NONE" then
            if A:GetEffectiveManaPool() ~= manaMax or casts() ~= baseCasts then wrong[#wrong + 1] = "no potion adds mana" end
        else
            expect(value)
        end
    end
    SpellCalc_settings.calcEffManaPotionTypeNew = "NONE"
    casts()
    emit(("effective mana pool: %d potion choices, rune and Innervate on %s (%s casts until out of mana without them)"):format(#choices,
        name(probe), tostring(baseCasts)))
    if #choices < 2 or #wrong > 0 then emit("FAIL effective mana pool choices: " .. (#choices < 2 and "no potion choices" or table.concat(wrong, "; "))) end
end

-- Cast times and costs as the client reports them for other spells than a 2 s cast for 100 mana: an instant
-- takes the global cooldown, a long cast its cast time; a spell without a cost has no effective cost and no per
-- mana or until out of mana values; rage, energy and health costs are labelled by their resource.
do
    local probe = sampleIds[1]
    local function calc(id)
        A:TriggerUpdate()
        settle()
        local status, cs = checkSpell(id)
        local lines, err = tooltipFor(id)
        local text = {}
        for _, l in ipairs(GameTooltip.__lines) do text[#text + 1] = (l:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
        -- The addon keeps one table per spell and calculates into it again: copy what is checked.
        local values = status == "ok" and { castTime = cs.castTime, effCastTime = cs.effCastTime, gcd = cs.gcd, baseCost = cs.baseCost,
            effectiveCost = cs.effectiveCost, costType = cs.costType } or { status = status }
        -- One line per row; a row starts with its label
        return values, lines and ("\n" .. table.concat(text, "\n") .. "\n") or ("\nerror: " .. tostring(err):gsub("\n.*", ""))
    end
    local function case(id, castTime, costs)
        __CAST_TIMES[id], __POWER_COSTS[id] = castTime, costs
        local cs, text = calc(id)
        __CAST_TIMES[id], __POWER_COSTS[id] = nil, nil
        return cs, text
    end
    local function perResource(text) return text:match("\n([DH]P[MRE]):") or "none" end
    local function show(text) return (text:gsub("^\n", ""):gsub("\n$", ""):gsub("\n", " / ")) end
    local wrong = {}
    local function expect(ok, what) if not ok then wrong[#wrong + 1] = what end end
    local _, manaText = calc(probe)
    local isHeal = perResource(manaText) == "HPM"
    local instant = case(probe, 0, nil)
    local long = case(probe, 3500, nil)
    local free, freeText = case(probe, nil, {})
    local _, rageText = case(probe, nil, { { type = Enum.PowerType.Rage, cost = 20 } })
    local _, energyText = case(probe, nil, { { type = Enum.PowerType.Energy, cost = 40 } })
    local _, healthText = case(probe, nil, { { type = -2, cost = 500 } })
    emit(("costs and cast times: %s %s s as an instant, %s s as a 3.5 s cast; per resource line %s for mana, %s for rage, %s for energy, %s for health; no cost: %s"):format(
        name(probe), tostring(instant.effCastTime), tostring(long.effCastTime), perResource(manaText), perResource(rageText), perResource(energyText),
        perResource(healthText), show(freeText)))
    expect(instant.castTime == 0 and instant.effCastTime == instant.gcd and instant.gcd == 1.5, "an instant doesn't take the global cooldown")
    expect(long.effCastTime == 3.5, "a 3.5 s cast doesn't take 3.5 s")
    expect(perResource(manaText) ~= "none", "no per mana line for a mana cost")
    expect(free.baseCost == 0 and perResource(freeText) == "none" and not freeText:find("OOM", 1, true) and not freeText:find("Effective cost", 1, true),
        "a spell without a cost shows a cost, per mana or until out of mana value")
    expect(perResource(rageText) == (isHeal and "none" or "DPR") and perResource(energyText) == (isHeal and "none" or "DPE"),
        "rage and energy costs aren't labelled per rage and per energy (a heal: no line)")
    expect(perResource(healthText) == "none", "a health cost gets a per mana line")
    for _, text in ipairs({ manaText, freeText, rageText, energyText, healthText }) do
        expect(not text:find("\n[%d%-]"), "a line without a label: " .. show(text))
    end
    if __CLASS == "DRUID" then
        -- Maul: rage back from the hit it replaces; Claw: energy as it is
        local maul, maulText = case(9881, 0, { { type = Enum.PowerType.Rage, cost = 10 } })
        local claw, clawText = case(9850, 0, { { type = Enum.PowerType.Energy, cost = 40 } })
        emit(("druid: Maul effective cost %s of 10 rage (%s), Claw %s of 40 energy (%s)"):format(tostring(maul.effectiveCost), perResource(maulText),
            tostring(claw.effectiveCost), perResource(clawText)))
        expect(maul.baseCost == 10 and maul.effectiveCost > 10 and perResource(maulText) == "DPR", "Maul's rage cost")
        expect(claw.effectiveCost == 40 and perResource(clawText) == "DPE", "Claw's energy cost")
    elseif __CLASS == "WARLOCK" then
        local _, tapText = case(11689, 0, { { type = -2, cost = 420 } })
        local _, funnelText = case(11695, 0, { { type = -2, cost = 140 } })
        emit(("warlock: health costs: Life Tap %s; Health Funnel %s"):format(show(tapText), show(funnelText)))
        expect(perResource(funnelText) == "none" and not tapText:find("error", 1, true), "Health Funnel's health cost gets a per mana line")
    end
    calc(probe)
    if #wrong > 0 then emit("FAIL costs and cast times: " .. table.concat(wrong, "; ")) end
end

-- Slash commands: the debug commands match the first word only and don't open the settings, the commands
-- ignore case and extra spaces, and a bad item link is a warning, not an error.
do
    local openToCategory, opened = Settings.OpenToCategory, 0
    Settings.OpenToCategory = function() opened = opened + 1 end
    local printsBefore = #__PRINTS
    local function run(command)
        local ok, err = xpcall(SlashCmdList.SPELLCALC, debug.traceback, command)
        if not ok then emit("FAIL /sc " .. command .. " raises an error: " .. tostring(err):gsub("\n.*", "")) end
    end
    run("cs " .. spellIds[1])
    local openedByDebug = opened
    run("tips")
    local tipsWarned = false
    for i = printsBefore + 1, #__PRINTS do
        if __PRINTS[i]:find("spellId is nil", 1, true) then tipsWarned = true end
    end
    local debugBefore = SpellCalc_settings.debug
    run("  Debug")
    local toggled = SpellCalc_settings.debug ~= debugBefore
    run("debug")
    run("dis 16 foo")
    opened = 0
    run("")
    Settings.OpenToCategory = openToCategory
    emit(("slash commands: /sc cs opened the settings %d times, /sc %s"):format(openedByDebug, opened == 1 and "opens them" or "doesn't open them"))
    if openedByDebug > 0 then emit("FAIL /sc cs opens the settings") end
    if tipsWarned then emit("FAIL /sc tips runs a debug command") end
    if not toggled or SpellCalc_settings.debug ~= debugBefore then emit("FAIL /sc Debug with a capital and spaces doesn't toggle debug output") end
    if opened ~= 1 then emit("FAIL /sc doesn't open the settings") end
end

-- The options table must pass AceConfig validation (it is only validated when the panel opens in game)
do
    local registry = LibStub("AceConfigRegistry-3.0")
    local ok, err = pcall(registry.GetOptionsTable, registry, ADDON, "dialog", "AceConfigDialog-3.0")
    if ok then emit("settings options table passes AceConfig validation")
    else emit("FAIL settings options table invalid: " .. tostring(err):gsub("\n.*", "")) end

    -- Custom resistances: the magic schools' values add to the resistance from the level difference, the armor
    -- value replaces the default armor of the target's level. The settings page says so.
    local physical = A.CONST.SCHOOL.PHYSICAL
    __TARGET = { name = "Elite", level = 63, creatureType = { "Humanoid", 7 }, class = "WARRIOR", isPlayer = false }
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local defaultArmor = A.Target.resistanceBase[physical]
    SpellCalc_settings.resOverrideArmor = 2000
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local overridden = A.Target.resistanceBase[physical]
    SpellCalc_settings.resOverrideArmor = 0
    __TARGET = nil
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
    local desc = ok and err.args.targetGroup.args.resDesc.name or ""
    emit(("custom armor 2000 on a level 63 target: %s armor (%s by default)"):format(tostring(overridden), tostring(defaultArmor)))
    if overridden ~= 2000 or not desc:find("Armor replaces the default armor", 1, true) then
        emit("FAIL the settings page doesn't say the custom armor replaces the target's default armor: " .. desc)
    end
end

-- Settings migration (version 3 -> current)
do
    local sv = SpellCalc_settings
    local expectedY = math.floor(50 * 0.36 + 0.5) - 6
    if sv.abPosition ~= nil or sv.abAnchor ~= "BOTTOM" or sv.abOffsetY ~= expectedY or (sv.version or 0) < 4 then
        emit(("FAIL settings migration: abPosition=%s abAnchor=%s abOffsetY=%s version=%s"):format(
            tostring(sv.abPosition), tostring(sv.abAnchor), tostring(sv.abOffsetY), tostring(sv.version)))
    else
        emit(("settings migrated to version %d (old 50%% position -> BOTTOM %+d px)"):format(sv.version, sv.abOffsetY))
    end
end

-- Action bar text: put calculated spells on the first 12 stock slots
do
    local abv = A.ActionBarValues
    local slotted = 0
    for _, id in ipairs(spellIds) do
        if slotted == 12 then break end
        if id ~= 6603 then
            slotted = slotted + 1
            __ACTION_SLOTS[slotted] = id
        end
    end
    for slot = 1, slotted do __FireEvent("ACTIONBAR_SLOT_CHANGED", slot) end
    __TickOnUpdate(50, 0.1) -- delayed full slot update after 3s, then the update loop
    local shown = 0
    for slot = 1, slotted do
        local text = abv:GetSlotText(slot)
        if text and text ~= "" then shown = shown + 1 end
    end
    emit(("action bar: %d of %d slotted spells show a value"):format(shown, slotted))
    if shown == 0 then emit("FAIL no action bar values shown") end

    -- The text must live on an overlay frame above the button's cooldown frame
    local button = _G.ActionButton1
    local fs, overlay
    for _, child in ipairs(button.__children) do
        for _, region in ipairs(child.__children or {}) do
            if region.__kind == "FontString" then fs, overlay = region, child end
        end
    end
    if not fs then
        emit("FAIL no action bar font string found on ActionButton1")
    else
        local ok = overlay:GetFrameLevel() > button.cooldown:GetFrameLevel()
        emit(("action bar text on an overlay at frame level %d, cooldown at %d"):format(overlay:GetFrameLevel(), button.cooldown:GetFrameLevel()))
        if not ok then emit("FAIL action bar text is not above the cooldown frame") end

        -- Every anchor and font style must apply
        local styleErrors = 0
        for _, anchor in ipairs({ "TOPLEFT", "TOP", "TOPRIGHT", "LEFT", "CENTER", "RIGHT", "BOTTOMLEFT", "BOTTOM", "BOTTOMRIGHT" }) do
            for _, flags in ipairs({ "NONE", "OUTLINE", "THICKOUTLINE", "MONOCHROME", "MONOCHROME,OUTLINE", "MONOCHROME,THICKOUTLINE" }) do
                for _, shadow in ipairs({ false, true }) do
                    SpellCalc_settings.abAnchor, SpellCalc_settings.abFontFlags, SpellCalc_settings.abShadow = anchor, flags, shadow
                    SpellCalc_settings.abOffsetX, SpellCalc_settings.abOffsetY = -4, 7
                    local okStyle, err = pcall(abv.UpdateStyle, abv)
                    local p = fs.__point
                    local expectedFlags = flags == "NONE" and "" or flags
                    if not okStyle or not p or p[1] ~= anchor or p[3] ~= anchor or p[4] ~= -4 or p[5] ~= 7
                        or fs.__flags ~= expectedFlags or (shadow and fs.__shadowOffset[1] == 0) or (not shadow and fs.__shadowOffset[1] ~= 0) then
                        styleErrors = styleErrors + 1
                        if styleErrors <= 3 then emit(("FAIL style %s/%s/%s not applied: %s"):format(anchor, flags, tostring(shadow), tostring(err))) end
                    end
                end
            end
        end
        emit(("action bar styles: %d anchor/outline/shadow combinations checked, %d wrong"):format(9 * 6 * 2, styleErrors))
    end
end

-- Macros: bar values and Macro tooltips must show the macro's current spell
do
    local abv = A.ActionBarValues
    local spellA, spellB = __ACTION_SLOTS[1], __ACTION_SLOTS[2]
    local textA, textB = abv:GetSlotText(1), abv:GetSlotText(2)
    __MACROS[3] = spellA
    __ACTION_SLOTS[25] = { "macro", spellA, "spell" } -- macro 3, currently casting spell A
    __ACTION_SLOTS[26] = { "macro", 3, "" }            -- a macro that casts no spell right now
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 25)
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 26)
    __TickOnUpdate(10, 0.1)
    local macroText, emptyText = abv:GetSlotText(25), abv:GetSlotText(26)
    -- The macro's conditions switch it to spell B; the client signals that with slot 0 (every slot)
    __ACTION_SLOTS[25] = { "macro", spellB, "spell" }
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    __TickOnUpdate(10, 0.1)
    local switchedText = abv:GetSlotText(25)
    emit(("macros: bar value %s (spell %s), %s after switching (spell %s), %q for a macro without a spell")
        :format(tostring(macroText), tostring(textA), tostring(switchedText), tostring(textB), tostring(emptyText or "")))
    if not macroText or macroText == "" or macroText ~= textA then emit("FAIL macro slot doesn't show its spell's value") end
    if switchedText ~= textB then emit("FAIL macro slot not updated after ACTIONBAR_SLOT_CHANGED 0") end
    if emptyText and emptyText ~= "" then emit("FAIL macro without a spell shows a value") end

    -- Tooltips: on the button (its action reports spell B), and elsewhere (macro 3 -> GetMacroSpell -> spell A)
    local function macroTooltip(owner)
        GameTooltip:ClearLines()
        GameTooltip:SetOwner(owner)
        for _, fn in ipairs(macroPostCalls) do
            local ok, err = xpcall(fn, debug.traceback, GameTooltip, { id = 3, type = Enum.TooltipDataType.Macro })
            if not ok then return nil, err end
        end
        return GameTooltip:NumLines()
    end
    local button = CreateFrame("Button")
    button.action = 25
    local onButton, err1 = macroTooltip(button)
    local elsewhere, err2 = macroTooltip(UIParent)
    GameTooltip:SetOwner(nil)
    local linesA, linesB = tooltipFor(spellA), tooltipFor(spellB)
    emit(("macro tooltips: %s lines on the button (spell %d lines), %s elsewhere (spell %d lines)")
        :format(tostring(onButton), linesB, tostring(elsewhere), linesA))
    if err1 or err2 then emit("FAIL macro tooltip error: " .. (tostring(err1 or err2):gsub("\n.*", ""))) end
    if onButton ~= linesB or elsewhere ~= linesA or linesA == 0 then emit("FAIL macro tooltips don't show the macro's spell") end
    -- A secret action on the button can't be compared: the tooltip shows the macro's current spell from
    -- GetMacroSpell (spell A) instead. The stub can't trap a comparison with a secret (see wow_env.lua), so the
    -- check is that the action's type is asked about before anything else is done with it: comparing it first
    -- gives false here and never gets to the question.
    local actionInfo, isSecret = GetActionInfo, A.api.IsSecret
    local secretType, typeAsked
    GetActionInfo = function(...)
        local a, b, c = actionInfo(...)
        secretType = __Secret(a)
        return secretType, __Secret(b), __Secret(c)
    end
    A.api.IsSecret = function(v)
        if secretType ~= nil and rawequal(v, secretType) then typeAsked = true end
        return isSecret(v)
    end
    local onSecret, err3 = macroTooltip(button)
    GetActionInfo, A.api.IsSecret = actionInfo, isSecret
    GameTooltip:SetOwner(nil)
    emit(("macro tooltips: %s lines on the button while its action is secret, asked whether it is: %s"):format(tostring(onSecret), tostring(typeAsked == true)))
    if err3 then emit("FAIL macro tooltip error with a secret action: " .. (tostring(err3):gsub("\n.*", ""))) end
    if onSecret ~= linesA then emit("FAIL a macro tooltip on a button whose action is secret doesn't show the macro's current spell") end
    if not typeAsked then emit("FAIL a macro tooltip uses its button's action without asking whether it is secret") end
    __ACTION_SLOTS[25], __ACTION_SLOTS[26], __MACROS[3] = nil, nil, nil
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
end

-- Items that heal or deal damage: an item action shows its use spell's value, and the Item tooltip shows
-- the spell's lines
do
    local abv = A.ActionBarValues
    local itemPostCalls = {}
    for _, pc in ipairs(__TOOLTIP_POSTCALLS) do
        if pc.kind == Enum.TooltipDataType.Item then itemPostCalls[#itemPostCalls + 1] = pc.fn end
    end
    -- Prefer Blessed Prayer Beads (19990); any mapped item otherwise
    local itemId, spellId = 19990, A.itemUseSpells and A.itemUseSpells[19990]
    if not spellId then
        for id, sp in pairs(A.itemUseSpells or {}) do itemId, spellId = id, sp; break end
    end
    local mapped = 0
    for _ in pairs(A.itemUseSpells or {}) do mapped = mapped + 1 end
    if not spellId then
        emit("FAIL no item use spells in the data")
    else
        __ACTION_SLOTS[27] = { "item", itemId }
        __ACTION_SLOTS[28] = spellId
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 27)
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 28)
        __TickOnUpdate(10, 0.1)
        local itemText, spellText = abv:GetSlotText(27), abv:GetSlotText(28)
        GameTooltip:ClearLines()
        local terr
        for _, fn in ipairs(itemPostCalls) do
            local ok, err = xpcall(fn, debug.traceback, GameTooltip, { id = itemId, type = Enum.TooltipDataType.Item })
            if not ok then terr = err end
        end
        local itemLines = GameTooltip:NumLines()
        local spellLines = tooltipFor(spellId)
        local status, cs = checkSpell(spellId)
        local e = status == "ok" and cs.effects[1] or nil
        emit(("item use spells: %d items mapped; item %d -> spell %d %s: bar value %s (spell %s), tooltip %d lines (spell %d), %s"):format(
            mapped, itemId, spellId, name(spellId), tostring(itemText), tostring(spellText), itemLines, spellLines,
            e and ("%.0f-%.0f avg %.0f"):format(e.min or 0, e.max or 0, e.avgCombined or 0) or status))
        if terr then emit("FAIL item tooltip error: " .. (tostring(terr):gsub("\n.*", ""))) end
        if not itemText or itemText == "" or itemText ~= spellText then emit("FAIL item action does not show its spell's value") end
        if itemLines == 0 or itemLines ~= spellLines then emit("FAIL item tooltip does not show the spell's lines") end
        if status ~= "ok" then emit("FAIL item use spell does not calculate: " .. tostring(cs)) end
        __ACTION_SLOTS[27], __ACTION_SLOTS[28] = nil, nil
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    end
end

-- Explosives hit once: a bomb's 2 aura charges belong to its stun, which damage breaks, not to the damage. Charges
-- only come with an aura the spell applies (Lightning Shield's orbs, Prayer of Mending's jumps).
do
    local AURA_EFFECTS = { [6] = true, [27] = true, [35] = true, [65] = true }
    local doubled, withoutAura = {}, {}
    for _, id in ipairs({ 4067, 19769 }) do
        local status, cs = checkSpell(id)
        local e = status == "ok" and cs.effects[1] or nil
        if not e or (cs.charges or 0) > 1 or not e.avgAfterMitigation or e.avgAfterMitigation > e.avgCombined + 1e-6 then
            doubled[#doubled + 1] = name(id)
        end
    end
    for id, info in pairs(A.spellInfo) do
        local aura = false
        for _, e in pairs(info.effects) do aura = aura or AURA_EFFECTS[e.effectType] or false end
        if (info.charges or 0) > 1 and not aura and #withoutAura < 5 then withoutAura[#withoutAura + 1] = name(id) end
    end
    emit(("explosives: %d of Big Bronze Bomb and Thorium Grenade hit more than once"):format(#doubled))
    if #doubled > 0 then emit("FAIL explosives hit more than once: " .. table.concat(doubled, ", ")) end
    if #withoutAura > 0 then emit("FAIL spells with charges but no aura: " .. table.concat(withoutAura, ", ")) end
end

-- Equip effects that can't apply are not in the item data: the ranged weapon hit of Forever's hunter items (none
-- of the classes can use a bow, gun or crossbow), hit for off-hand attacks only (Vaelorian's Clutches), and the
-- parts that only work in some zones ("In a Forest or Grassland area", "in Haunted areas"; the zones are server
-- data). An item's unconditional part stays.
do
    local ET = A.CONST.EFFECT_TYPE
    local function total(itemId, effectType)
        local sum = 0
        for _, e in ipairs(A.itemEffects[itemId] or {}) do
            if e.type == effectType then sum = sum + e.value end
        end
        return sum
    end
    local hit = total(13255, ET.GLOBAL_FLAT_HIT_CHANCE) + total(22207, ET.GLOBAL_FLAT_HIT_CHANCE)
    local zoneMp5, sealMp5, runePen = total(18472, ET.MOD_MANA_PER_5) + total(279892, ET.MOD_MANA_PER_5), total(271905, ET.MOD_MANA_PER_5),
        total(21565, ET.SCHOOLMOD_RESISTANCE_PENETRATION)
    emit(("item effects: ranged hit %s, zone-only mp5 %s, Enriched Seal mp5 %s, Rune of Perfection penetration %s"):format(hit, zoneMp5, sealMp5, runePen))
    if hit ~= 0 then emit("FAIL Trueaim Gauntlets or Sash of the Grand Hunt add their ranged weapon hit to every attack") end
    if zoneMp5 ~= 0 or sealMp5 ~= 3 or runePen ~= 3 then emit("FAIL equip effects that only work in some zones are counted everywhere") end

    local bare = A.stats.hitBonus.val
    __INVENTORY[10] = 278264
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    settle()
    local withGloves = A.stats.hitBonus.val
    __INVENTORY[10] = nil
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    settle()
    emit(("item effects: hit bonus %s, with Vaelorian's Clutches %s"):format(bare, withGloves))
    if withGloves ~= bare then emit("FAIL Vaelorian's Clutches add their off-hand hit to every attack") end

    -- Items only the hotfix snapshot has are in the file of the class their hotfix row allows: the shaman's and the
    -- warlock's Royal Seal of Eldre'Thalas.
    for itemId, class in pairs({ [18471] = "SHAMAN", [18467] = "WARLOCK" }) do
        if (A.itemEffects[itemId] ~= nil) ~= (class == __CLASS) then
            emit(("FAIL Royal Seal of Eldre'Thalas %d is %s for a %s, only a %s can use it"):format(itemId, A.itemEffects[itemId] and "loaded" or "missing", __CLASS, class))
        end
    end
end

-- Items that restore mana: a potion (direct) and a drink or periodic one
do
    local abv = A.ActionBarValues
    local function effectOf(itemId)
        local sp = A.itemUseSpells and A.itemUseSpells[itemId]
        local info = sp and A.spellInfo[sp]
        return info and info.effects[1], sp
    end
    local function findItem(match)
        if match(13444) then return 13444 end -- Major Mana Potion
        local best
        for itemId in pairs(A.itemUseSpells or {}) do
            if match(itemId) and (not best or itemId < best) then best = itemId end
        end
        return best
    end
    local SET, SAT = A.CONST.SPELL_EFFECT_TYPES, A.CONST.SPELL_AURA_TYPES
    local potion = findItem(function(id) local e = effectOf(id); return e ~= nil and e.effectType == SET.SPELL_EFFECT_ENERGIZE end)
    local periodic = findItem(function(id) local e = effectOf(id); return e ~= nil and e.effectType == SET.SPELL_EFFECT_APPLY_AURA
        and (e.auraType == SAT.SPELL_AURA_PERIODIC_ENERGIZE or e.auraType == SAT.SPELL_AURA_MOD_POWER_REGEN) end)
    if not potion or not periodic then
        emit(("FAIL mana items missing from the data (potion %s, periodic %s)"):format(tostring(potion), tostring(periodic)))
    else
        __ACTION_SLOTS[29] = { "item", potion }
        __ACTION_SLOTS[30] = { "item", periodic }
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 29)
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 30)
        __TickOnUpdate(10, 0.1)
        local _, potionSpell = effectOf(potion)
        local _, periodicSpell = effectOf(periodic)
        local ps, pcs = checkSpell(potionSpell)
        local ds, dcs = checkSpell(periodicSpell)
        local pe = ps == "ok" and pcs.effects[1] or nil
        local de = ds == "ok" and dcs.effects[1] or nil
        local potionText, periodicText = abv:GetSlotText(29), abv:GetSlotText(30)
        emit(("mana items: %s [%d] %s, mana %s (bar %s); %s [%d] %s, mana %s per tick x %s (bar %s)"):format(
            name(potionSpell), potionSpell, ps, pe and ("%.0f-%.0f"):format(pe.min, pe.max) or "?", tostring(potionText),
            name(periodicSpell), periodicSpell, ds, de and ("%.1f"):format(de.avgCombined) or "?", de and tostring(de.ticks) or "?", tostring(periodicText)))
        if not pe or pe.avgCombined <= 0 or bit.band(pe.effectFlags, A.CONST.ADDON_EFFECT_FLAGS.MANA_RESTORE) == 0 then emit("FAIL mana potion has no mana value") end
        if not potionText or potionText == "" then emit("FAIL mana potion shows no bar value") end
        if not de or not de.ticks or de.ticks < 2 or math.abs(de.avgAfterMitigation - de.avgCombined * de.ticks) > 1e-6 then emit("FAIL periodic mana item total is not ticks x per tick") end
        if not periodicText or periodicText == "" then emit("FAIL periodic mana item shows no bar value") end
        __ACTION_SLOTS[29], __ACTION_SLOTS[30] = nil, nil
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    end
end

-- Action bars 6-8 (slots 145-180): first and last slot of each
do
    local abv = A.ActionBarValues
    local slots = { 145, 156, 157, 168, 169, 180 }
    for i, slot in ipairs(slots) do
        __ACTION_SLOTS[slot] = __ACTION_SLOTS[i]
        __FireEvent("ACTIONBAR_SLOT_CHANGED", slot)
    end
    __TickOnUpdate(10, 0.1)
    local shown = 0
    for i, slot in ipairs(slots) do
        local text = abv:GetSlotText(slot)
        if text and text ~= "" and text == abv:GetSlotText(i) then shown = shown + 1 end
    end
    emit(("action bars 6-8: %d of %d slots show their spell's value"):format(shown, #slots))
    if shown ~= #slots then emit("FAIL action bars 6-8 don't show values") end
    for _, slot in ipairs(slots) do __ACTION_SLOTS[slot] = nil end
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
end

-- Paging the main bar (Shift+number, a druid's forms, stealth): the first button shows the spell of the page
-- shown, also between two pages that are not the first (cat form to bear form), after a full slot update and
-- after a change on another page. Page 3 is also the right bar's own slots, which keep showing there.
do
    local abv = A.ActionBarValues
    local bySlot, texts = {}, {}
    for i = 1, 12 do
        local text = abv:GetSlotText(i)
        if text and text ~= "" and not texts[text] and #bySlot < 5 then
            texts[text] = true
            bySlot[#bySlot + 1] = { spell = __ACTION_SLOTS[i], text = text }
        end
    end
    if #bySlot < 5 then
        emit("FAIL paging: fewer than 5 spells with different bar values")
    else
        local pageSpell = { [1] = bySlot[1], [2] = bySlot[2], [3] = bySlot[3], [7] = bySlot[4], [9] = bySlot[5] }
        local saved1 = __ACTION_SLOTS[1]
        __ACTION_SLOTS[1] = bySlot[1].spell
        for page, entry in pairs(pageSpell) do
            if page > 1 then __ACTION_SLOTS[(page - 1) * 12 + 1] = entry.spell end
        end
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
        __TickOnUpdate(20, 0.1)
        local wrong, steps = {}, {}
        for _, page in ipairs({ 2, 3, 1, 7, 9, 7, 1, 9, 2, 1 }) do
            MainActionBar:SetAttribute("actionpage", page)
            __TickOnUpdate(20, 0.1)
            local shownPaged = abv:GetSlotText(1)
            __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
            __FireEvent("UPDATE_MACROS")
            for other in pairs(pageSpell) do
                if other ~= page then __FireEvent("ACTIONBAR_SLOT_CHANGED", (other - 1) * 12 + 1) end
            end
            __TickOnUpdate(20, 0.1)
            local shownAfter = abv:GetSlotText(1)
            steps[#steps + 1] = ("%d:%s/%s"):format(page, tostring(shownPaged), tostring(shownAfter))
            if shownPaged ~= pageSpell[page].text or shownAfter ~= pageSpell[page].text then
                wrong[#wrong + 1] = ("page %d shows %s then %s (expected %s)"):format(page, tostring(shownPaged), tostring(shownAfter), pageSpell[page].text)
            end
        end
        local rightBar = abv:GetSlotText(25)
        emit("paging: main bar pages and the first button's value " .. table.concat(steps, " "))
        if #wrong > 0 then emit("FAIL paging: a button shows another page's spell: " .. table.concat(wrong, "; ")) end
        if rightBar ~= pageSpell[3].text then emit("FAIL paging: the right bar's slot 25 no longer shows its own spell: " .. tostring(rightBar)) end
        __ACTION_SLOTS[1] = saved1
        for page in pairs(pageSpell) do
            if page > 1 then __ACTION_SLOTS[(page - 1) * 12 + 1] = nil end
        end
        __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
        __TickOnUpdate(20, 0.1)
    end
end

-- Every choice of Settings > Actionbar > Shown values, on up to two spells of each kind (damage shields like
-- Thorns, absorbs, Prayer of Mending, periodic, mana, direct): a value on every button, no placeholder text
-- (DMY!, ERR!), no Lua error; "Avg. crit" shows an absorb's normal value, it can't crit. Then a spell whose
-- calculation fails: one error, and the other buttons still update.
do
    local abv = A.ActionBarValues
    local F = A.CONST.ADDON_EFFECT_FLAGS
    local registry = LibStub("AceConfigRegistry-3.0")
    local okOptions, options = pcall(registry.GetOptionsTable, registry, ADDON, "dialog", "AceConfigDialog-3.0")
    local valueArgs = okOptions and options.args.actionbarGroup.args.valueSettings.args
    local function kindOf(cs)
        local e = cs.effects[1]
        local flags = e.effectFlags
        if bit.band(flags, F.TRIGGERED_SPELL) > 0 and not cs.dualWield and e.spellData then flags = e.spellData.effects[1].effectFlags end
        for _, kind in ipairs({ "DUMMY_AURA", "DMG_SHIELD", "ABSORB", "MANA_RESTORE", "DURATION" }) do
            if bit.band(flags, F[kind]) > 0 then return kind end
        end
        return "DIRECT"
    end
    local picked, pickedKind, perKind, saved = {}, {}, {}, {}
    local candidates = { 401859, 8914, 13033, 10193 } -- Prayer of Mending, Thorns, Ice Barrier, Mana Shield
    for _, id in ipairs(spellIds) do candidates[#candidates + 1] = id end
    for _, id in ipairs(candidates) do
        if #picked == 12 then break end
        local status, cs = "nil", nil
        if A.spellInfo[id] and id ~= 6603 then status, cs = checkSpell(id) end
        if status == "ok" and not pickedKind[id] then
            local kind = kindOf(cs)
            if (perKind[kind] or 0) < 2 then
                perKind[kind] = (perKind[kind] or 0) + 1
                pickedKind[id] = kind
                picked[#picked + 1] = id
            end
        end
    end
    for slot = 1, 12 do saved[slot] = __ACTION_SLOTS[slot]; __ACTION_SLOTS[slot] = picked[slot] end
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    __TickOnUpdate(30, 0.1)

    local bad, combinations = {}, 0
    local errorsBefore = #__ERRORS
    if not valueArgs then
        emit("FAIL shown values: no options table: " .. tostring(options))
    else
        for _, key in ipairs({ "abDirectValue", "abDurationValue", "abDmgShieldValue", "abManaRestoreValue" }) do
            local original, choices = SpellCalc_settings[key], {}
            for value in pairs(valueArgs[key].values) do choices[#choices + 1] = value end
            table.sort(choices)
            for _, value in ipairs(choices) do
                combinations = combinations + 1
                SpellCalc_settings[key] = value
                A:TriggerUpdate()
                settle()
                __TickOnUpdate(30, 0.1)
                for slot, id in ipairs(picked) do
                    local text = abv:GetSlotText(slot)
                    if not text or text == "" or text == "DMY!" or text == "ERR!"
                        or (key == "abDirectValue" and value == "avgCrit" and pickedKind[id] == "ABSORB" and text == "0") then
                        if #bad < 6 then bad[#bad + 1] = ("%s=%s: %s %q"):format(key, value, name(id), tostring(text)) end
                    end
                end
            end
            SpellCalc_settings[key] = original
        end
    end
    local newErrors = #__ERRORS - errorsBefore
    local kinds = {}
    for kind, n in pairs(perKind) do kinds[#kinds + 1] = kind .. " " .. n end
    table.sort(kinds)
    emit(("shown values: %d choices on %d spells (%s), %d wrong, %d Lua errors"):format(combinations, #picked, table.concat(kinds, ", "), #bad, newErrors))
    if #bad > 0 then emit("FAIL shown values: a button shows no value or a placeholder: " .. table.concat(bad, "; ")) end
    if newErrors > 0 then emit("FAIL shown values raise a Lua error: " .. (tostring(__ERRORS[errorsBefore + 1]):gsub("\n.*", ""))) end

    -- A calculation that raises an error on one button
    A:TriggerUpdate()
    settle()
    __TickOnUpdate(30, 0.1)
    local failing, getCalced = picked[1], A.GetCalcedSpell
    A.GetCalcedSpell = function(self, id, ...)
        if id == failing then error("planted calculation error") end
        return getCalced(self, id, ...)
    end
    abv:Clear()
    errorsBefore = #__ERRORS
    A:TriggerUpdate()
    settle()
    __TickOnUpdate(30, 0.1)
    local plantedErrors, refilled = #__ERRORS - errorsBefore, 0
    for slot = 2, #picked do
        local text = abv:GetSlotText(slot)
        if text and text ~= "" then refilled = refilled + 1 end
    end
    A.GetCalcedSpell = getCalced
    for i = errorsBefore + 1, #__ERRORS do __ERRORS[i] = nil end
    emit(("bar update with a failing calculation: %d errors, %d of %d other buttons updated"):format(plantedErrors, refilled, #picked - 1))
    if plantedErrors ~= 1 or refilled ~= #picked - 1 then emit("FAIL one failing calculation repeats its error or stops the other buttons from updating") end

    for slot = 1, 12 do __ACTION_SLOTS[slot] = saved[slot] end
    A:TriggerUpdate()
    settle()
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    __TickOnUpdate(30, 0.1)
end

-- Every tooltip of the class, its lines without colour codes; and the number of line halves (a double line has
-- two) matching a pattern, with an example.
local function allTooltips()
    local result = {}
    for _, id in ipairs(spellIds) do
        if tooltipFor(id) then
            local copy = {}
            for i, l in ipairs(GameTooltip.__lines) do copy[i] = (l:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
            result[id] = copy
        end
    end
    return result
end
local function countLines(tips, pattern)
    local n, example = 0, nil
    for id, lines in pairs(tips) do
        for _, l in ipairs(lines) do
            for part in (l .. " || "):gmatch("(.-) || ") do
                if part:find(pattern) then
                    n = n + 1
                    example = example or (name(id) .. ": " .. l)
                end
            end
        end
    end
    return n, example
end

-- Tooltip settings: a line shows only with the toggle that names it. With every toggle off only the effect titles
-- are left: no Total or On Hit (Hit value), On Crit (Critical), Dodge, Parry, Glancing or Block (Hit chance). The
-- combined block's "DOOM (spam)" follows Done until oom, not Per mana, and no per mana value is negative. Line
-- labels are words, not locale keys ("HEAL").
do
    local TOGGLES = { "ttHit", "ttCrit", "ttAverages", "ttPower", "ttHitChance", "ttHitDetail", "ttResist", "ttPerSecond",
        "ttEffCost", "ttPerMana", "ttToOom", "ttCombined", "ttShowBuffs" }
    local saved = {}
    for _, key in ipairs(TOGGLES) do saved[key] = SpellCalc_settings[key] end
    local ACRONYMS = { DPS = true, HPS = true, DPSC = true, HPSC = true, DPM = true, HPM = true, DPMC = true, HPMC = true,
        DOOM = true, HOOM = true, DPR = true, DPE = true }
    local GATED = { "^Total:", "^On Hit:", "^On Crit:", "^Extra DoT:", "^Dodge:", "^Parry:", "^Glancing:", "^Block:", "^Hit chance:" }

    local defaults = allTooltips()
    local totals, dodges = countLines(defaults, "^Total:"), countLines(defaults, "^Dodge:")
    local keys = {}
    for _, lines in pairs(defaults) do
        for _, l in ipairs(lines) do
            for part in (l .. " || "):gmatch("(.-) || ") do
                local label = part:match("^([%u_]+): ")
                if label and not ACRONYMS[label] and #keys < 3 then keys[#keys + 1] = l end
            end
        end
    end

    for _, key in ipairs(TOGGLES) do SpellCalc_settings[key] = false end
    local off = allTooltips()
    local left, leftExample = 0, nil
    for _, pattern in ipairs(GATED) do
        local n, example = countLines(off, pattern)
        left = left + n
        leftExample = leftExample or example
    end

    for _, key in ipairs(TOGGLES) do SpellCalc_settings[key] = saved[key] end
    SpellCalc_settings.ttCombined = true
    local function spamOom() return countLines(allTooltips(), "^[DH]OOM %(spam%):") end
    local withBoth = spamOom()
    SpellCalc_settings.ttToOom = false
    local withoutToOom, example = spamOom()
    SpellCalc_settings.ttToOom, SpellCalc_settings.ttPerMana = true, false
    local withoutPerMana = spamOom()
    SpellCalc_settings.ttPerMana = true
    local negative, negativeExample = countLines(allTooltips(), "^[DH][PO][MO]M?C?[^:]*: %-")
    for _, key in ipairs(TOGGLES) do SpellCalc_settings[key] = saved[key] end

    emit(("tooltip toggles: %d Total and %d Dodge lines by default, %d gated lines with every toggle off; combined DOOM (spam) %d, %d without Done until oom, %d without Per mana; %d negative per mana values"):format(
        totals, dodges, left, withBoth, withoutToOom, withoutPerMana, negative))
    if totals == 0 or dodges == 0 then emit("FAIL tooltips show no Total or Dodge line with the default settings") end
    if left > 0 then emit("FAIL a tooltip line shows with its toggle off: " .. leftExample) end
    if withoutToOom > 0 then emit("FAIL the combined DOOM (spam) line shows with Done until oom off: " .. tostring(example)) end
    if withBoth > 0 and withoutPerMana == 0 then emit("FAIL the combined DOOM (spam) line needs Per mana") end
    if negative > 0 then emit("FAIL a tooltip shows a negative per mana value: " .. negativeExample) end
    if #keys > 0 then emit("FAIL a tooltip line is labelled with a locale key: " .. table.concat(keys, "; ")) end
end

local baseSamples = {}
for _, id in ipairs(sampleIds) do baseSamples[id] = sampleLine(id) end

-- All talents at max rank through the simulated trait API
local talentCount = 0
for i, t in ipairs(A.talentDataRaw or {}) do
    __TALENT_TREE[i] = { spellId = t.spellId, maxRanks = t.maxRanks or 5 }
    __TALENT_RANKS[t.spellId] = t.maxRanks or 5
    talentCount = talentCount + 1
end
__FireEvent("TRAIT_CONFIG_UPDATED", 4001)
settle()

local applied = 0
for _, t in ipairs(A.talentDataRaw or {}) do
    if A.GetTalentRankBySpellId and A:GetTalentRankBySpellId(t.spellId) > 0 then applied = applied + 1 end
end
emit(("talents: %d in data, %d read back as learned through the trait API"):format(talentCount, applied))
if talentCount > 0 and applied ~= talentCount then emit("FAIL talents not all read back from the trait API") end

local talented = runAll("all talents")
local changed = 0
for id, v in pairs(talented) do
    if base[id] and math.abs(base[id] - v) > 1e-6 then changed = changed + 1 end
end
emit(("talents changed the average of %d spells"):format(changed))

-- Every talent at once leaves a cost to pay with almost no mana regeneration (no Spirit: 3 mana per second while
-- casting) and each spell's own mana cost from the data (refunds such as Master of Elements' are a share of it):
-- a mana cost the talents' refunds cover completely (a chance of 100% where the talent says 10%) or a negative per
-- mana or until out of mana value is a wrong talent value.
do
    local manaRegen, unitStat = GetManaRegen, UnitStat
    GetManaRegen = function() return 0, 0 end
    UnitStat = function(unit, i) if i == 5 then return 0, 0, 0, 0 end return unitStat(unit, i) end
    for _, id in ipairs(spellIds) do
        local info = A.spellInfo[id]
        local cost = info.baseCost or (info.baseCostPct and A.stats.baseMana * info.baseCostPct / 100)
        if cost and cost > 0 then __POWER_COSTS[id] = { { type = Enum.PowerType.Mana, cost = cost } } end
    end
    A:UpdateManaRegen()
    A:TriggerUpdate()
    settle()
    local free = {}
    for _, id in ipairs(spellIds) do
        local status, cs = checkSpell(id)
        if status == "ok" and cs.costType == Enum.PowerType.Mana and (cs.baseCost or 0) > 0 then
            local negative = false
            for _, e in ipairs(cs.effects) do
                if (e.perResource or 0) < 0 or (e.doneToOom or 0) < 0 then negative = true end
            end
            if cs.effectiveCost <= 0 or negative then
                free[#free + 1] = ("%s (%s of %s)"):format(name(id), tostring(cs.effectiveCost), tostring(cs.baseCost))
            end
        end
    end
    GetManaRegen, UnitStat = manaRegen, unitStat
    __POWER_COSTS = {}
    A:UpdateManaRegen()
    A:TriggerUpdate()
    settle()
    emit(("all talents: %d spells with a mana cost the talents cover completely without regeneration"):format(#free))
    if #free > 0 then emit("FAIL talents cover the whole mana cost or give negative per mana values: " .. table.concat(free, ", ", 1, math.min(#free, 6))) end
end

-- Each talent on its own at its highest rank: it changes some number of some spell, or its effect doesn't reach
-- the calculation. Except the talents below, which need a state the class checks set up themselves, or change
-- nothing the addon shows.
do
    local NEEDS_STATE = {
        DRUID = { [16940] = "Brutal Impact: stun duration" },
        MAGE = { [11210] = "Arcane Subtlety: a target with resistances", [11124] = "Fire Power: your Fire effects on the target",
            [11170] = "Shatter: a frozen target" },
        PALADIN = { [20111] = "Two-Handed Weapon Specialization: a two-hander" },
        PRIEST = { [1310076] = "Early Demise: a target at or below 20% health", [14747] = "Improved Inner Fire: Inner Fire's charges",
            [1309969] = "Power in Light: your Holy Fire or Shadow Word: Pain on the target", [425280] = "Renewed Hope: Weakened Soul on the target" },
        WARLOCK = { [440870] = "Decimation: a target below 35% health", [1293695] = "Demonic Brand: charges",
            [17793] = "Improved Shadow Bolt: Shadow Vulnerability on the target", [23785] = "Master Demonologist: a demon",
            [427712] = "Pandemic: periodic damage never crits (README)", [426316] = "Shadow and Flame: after Conflagrate",
            [437032] = "Soul Harvest: a target below 35% health", [17804] = "Soul Siphon: your afflictions on the target" },
    }
    local allTree = {}
    for i, t in ipairs(__TALENT_TREE) do allTree[i] = t end
    local function learn(tree)
        for i = #__TALENT_TREE, 1, -1 do __TALENT_TREE[i] = nil end
        for k in pairs(__TALENT_RANKS) do __TALENT_RANKS[k] = nil end
        for i, t in ipairs(tree) do
            __TALENT_TREE[i] = t
            __TALENT_RANKS[t.spellId] = t.maxRanks
        end
        __FireEvent("TRAIT_CONFIG_UPDATED", 4001)
        settle()
    end
    local before = fingerprint()
    learn({})
    local plain = fingerprint()
    local useless = {}
    for _, t in ipairs(allTree) do
        learn({ t })
        local changedSpells = 0
        for id, v in pairs(fingerprint()) do
            if plain[id] ~= v then changedSpells = changedSpells + 1 end
        end
        if changedSpells == 0 and not (NEEDS_STATE[__CLASS] or {})[t.spellId] then
            useless[#useless + 1] = ("%s %d"):format(name(t.spellId), t.spellId)
        end
    end
    learn(allTree)
    local differ = 0
    for id, v in pairs(fingerprint()) do if before[id] ~= v then differ = differ + 1 end end
    table.sort(useless)
    emit(("talents one at a time: %d checked, %d change no spell without a state"):format(#allTree, #useless))
    if #useless > 0 then emit("FAIL talents whose effect changes no spell: " .. table.concat(useless, ", ")) end
    if differ > 0 then emit(("FAIL %d spells differ after learning the talents one at a time and all again"):format(differ)) end
end

local talentSamples = {}
for _, id in ipairs(sampleIds) do talentSamples[id] = sampleLine(id) end

-- Tooltip > Show buffs: the talents and buffs a spell's numbers use, under one heading; none for a spell that
-- uses none, and never an empty line.
do
    SpellCalc_settings.ttShowBuffs = true
    local tips = allTooltips()
    SpellCalc_settings.ttShowBuffs = false
    local listed, bare, example = 0, 0, nil
    for id, lines in pairs(tips) do
        for i, l in ipairs(lines) do
            if l == "Considered buffs:" then
                local nextLine = lines[i + 1]
                if nextLine and nextLine ~= "" and i + 1 == #lines then
                    listed = listed + 1
                else
                    bare = bare + 1
                    example = example or name(id)
                end
            end
        end
        for _, l in ipairs(lines) do
            if l == "" then
                bare = bare + 1
                example = example or name(id)
            end
        end
    end
    emit(("show buffs: %d tooltips list buffs, %d with an empty list or line"):format(listed, bare))
    if listed == 0 then emit("FAIL no tooltip lists the talents it uses") end
    if bare > 0 then emit("FAIL a tooltip shows an empty buff list or line: " .. example) end
end

-- Assumed target auras, set through the generated settings options like a player would
local settingsArgs = A.AssumedTargetAuraSettings and A.AssumedTargetAuraSettings() or {}
local offered, enabled = 0, 0
for key, group in pairs(settingsArgs) do
    if type(group) == "table" and group.type == "group" then
        for _, option in pairs(group.args) do
            offered = offered + 1
            if type(option.name) ~= "string" or option.name:match("^spell %d+") then
                emit(("FAIL target aura option in %s has no spell name: %s"):format(key, tostring(option.name)))
            end
            local ok, err = pcall(function()
                if option.type == "range" then option.set(nil, option.max) else option.set(nil, true) end
                local v = option.get()
                if not v or v == 0 then error("option " .. tostring(option.name) .. " did not keep its value") end
                if type(option.desc) == "function" then option.desc() end
            end)
            if ok then enabled = enabled + 1 else emit("FAIL target aura option in " .. key .. ": " .. tostring(err)) end
        end
    end
end
settle()
local withAuras = runAll("assumed target auras")
local auraChanged = 0
for id, v in pairs(withAuras) do
    if talented[id] and math.abs(talented[id] - v) > 1e-6 then auraChanged = auraChanged + 1 end
end
emit(("target auras: %d offered to this class, %d enabled through the options, changed the average of %d spells"):format(offered, enabled, auraChanged))
if offered > 0 and auraChanged == 0 then emit("FAIL assumed target auras changed no spell") end

for _, id in ipairs(sampleIds) do
    emit(("sample %s [%d]: %s | talents %s | + target auras %s"):format(name(id), id, baseSamples[id], talentSamples[id], sampleLine(id)))
end

-- Clearing them must restore the talent-only numbers
if settingsArgs.clearAll then settingsArgs.clearAll.func() end
settle()
local cleared = runAll("target auras cleared")
local notRestored = 0
for id, v in pairs(cleared) do
    if talented[id] and math.abs(talented[id] - v) > 1e-6 then notRestored = notRestored + 1 end
end
if notRestored > 0 then emit(("FAIL %d spells differ after clearing the target auras"):format(notRestored)) end

-- Each target aura offered on its own (with every talent learned): it changes some number of some spell of the
-- class, or it has no use in the list. Other classes' debuffs are offered to every class (README): Judgement of
-- the Crusader's Holy spell power changes no spell of a druid, mage, shaman or warlock.
do
    local OFFERED_WITHOUT_USE = { [20303] = { DRUID = true, MAGE = true, SHAMAN = true, WARLOCK = true } }
    local plain = fingerprint()
    local useless, checked = {}, 0
    for _, group in pairs(settingsArgs) do
        if type(group) == "table" and group.type == "group" then
            for key, option in pairs(group.args) do
                local exempt = OFFERED_WITHOUT_USE[tonumber(key:match("^aura(%d+)$"))]
                if option.set and not (exempt and exempt[__CLASS]) then
                    if option.type == "range" then option.set(nil, option.max) else option.set(nil, true) end
                    settle()
                    local changedSpells = 0
                    for id, v in pairs(fingerprint()) do
                        if plain[id] ~= v then changedSpells = changedSpells + 1 end
                    end
                    checked = checked + 1
                    if changedSpells == 0 then useless[#useless + 1] = tostring(option.name) end
                    settingsArgs.clearAll.func()
                    settle()
                end
            end
        end
    end
    table.sort(useless)
    emit(("target auras one at a time: %d checked, %d change no spell of the class"):format(checked, #useless))
    if #useless > 0 then emit("FAIL target auras that change no spell of the class on their own: " .. table.concat(useless, ", ")) end
end

-- A target aura whose spell the client doesn't know (removed by a patch or hotfix): neither offered nor applied
do
    local GHOST = 99999901
    A.aurasTarget[GHOST] = { { type = A.CONST.EFFECT_TYPE.TARGET_SCHOOLMOD_DMG_TAKEN_PCT, affectMask = 126, value = 50 } }
    table.insert(A.assumableTargetAuras, { spellId = GHOST, class = __CLASS, maxStacks = 1 })
    local offeredGhost = false
    for _, group in pairs(A.AssumedTargetAuraSettings()) do
        if type(group) == "table" and group.type == "group" and group.args["aura" .. GHOST] then offeredGhost = true end
    end
    SpellCalc_settings.assumedTargetAuras[GHOST] = 1
    A:UpdateAssumedTargetAuras()
    settle()
    local changedByGhost = 0
    for id, v in pairs(runAll("unknown target aura selected")) do
        if cleared[id] and math.abs(cleared[id] - v) > 1e-6 then changedByGhost = changedByGhost + 1 end
    end
    emit(("unknown target aura: offered %s, changed %d spells"):format(tostring(offeredGhost), changedByGhost))
    if offeredGhost then emit("FAIL a target aura whose spell the client doesn't know is offered") end
    if changedByGhost > 0 then emit("FAIL a target aura whose spell the client doesn't know is applied") end
    SpellCalc_settings.assumedTargetAuras[GHOST] = nil
    A:UpdateAssumedTargetAuras()
    table.remove(A.assumableTargetAuras)
    A.aurasTarget[GHOST] = nil
    settle()
end

-- "From caster" auras of other classes, left selected by another character (the settings are shared by the
-- account): they only change their own class's spells, so they must not be applied here.
do
    local foreign = {}
    for _, aura in ipairs(A.assumableTargetAuras) do
        if aura.fromCaster and aura.class ~= __CLASS then
            foreign[#foreign + 1] = aura.spellId
            SpellCalc_settings.assumedTargetAuras[aura.spellId] = aura.maxStacks
        end
    end
    local ok, err = pcall(A.UpdateAssumedTargetAuras, A)
    settle()
    local changedByForeign = 0
    for id, v in pairs(runAll("other classes' target auras selected")) do
        if cleared[id] and math.abs(cleared[id] - v) > 1e-6 then changedByForeign = changedByForeign + 1 end
    end
    emit(("other classes' own-damage target auras: %d selected, changed %d spells"):format(#foreign, changedByForeign))
    if not ok then emit("FAIL applying another class's target auras raised an error: " .. tostring(err)) end
    if changedByForeign > 0 then emit("FAIL target auras that only change another class's damage are applied") end
    for _, spellId in ipairs(foreign) do SpellCalc_settings.assumedTargetAuras[spellId] = nil end
    A:UpdateAssumedTargetAuras()
    settle()
end

-- A few player buffs from the generated aura data through the C_UnitAuras path
local auraIds = {}
for id in pairs(A.aurasPlayer or {}) do auraIds[#auraIds + 1] = id end
table.sort(auraIds)
local auraList = {}
for i = 1, math.min(25, #auraIds) do
    local id = auraIds[math.floor(i * #auraIds / 26) + 1]
    auraList[#auraList + 1] = { name = __SPELL_NAMES[id] or ("spell " .. id), spellId = id, applications = 1,
        sourceUnit = "player", auraInstanceID = i, duration = 0, expirationTime = 0, isHelpful = true }
end
local mp5NoBuffs = A.stats.mp5.val -- the enchant check after the restriction expects this again
__AURAS.player = auraList
__FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
settle()
local buffed = runAll("with " .. #auraList .. " buffs")

-- Every player aura in the data, applied in batches through the aura API and removed again: no Lua errors, and
-- the numbers return to the buffed state afterwards. Batches overlap for one scan (the new batch is applied
-- before the old one is removed), like a buff replaced by another rank or Master Demonologist by another demon.
do
    local ids = {}
    for id in pairs(A.aurasPlayer or {}) do ids[#ids + 1] = id end
    table.sort(ids)
    local errorsBefore = #__ERRORS
    local batches = 0
    for first = 1, #ids, 40 do
        local batch = {}
        for i = first, math.min(first + 39, #ids) do
            local id = ids[i]
            batch[#batch + 1] = { name = __SPELL_NAMES[id] or ("spell " .. id), spellId = id, applications = 1,
                sourceUnit = "player", auraInstanceID = 5000 + i, duration = 0, expirationTime = 0, isHelpful = true }
        end
        __AURAS.player = batch
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        batches = batches + 1
    end
    __AURAS.player = auraList
    __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
    settle()
    local notRestored = 0
    for id, v in pairs(runAll("after every player aura")) do
        if buffed[id] and math.abs(buffed[id] - v) > 1e-6 then notRestored = notRestored + 1 end
    end
    local newErrors = #__ERRORS - errorsBefore
    emit(("player auras: %d applied in %d batches and removed, %d Lua errors, %d spells differ afterwards"):format(#ids, batches, newErrors, notRestored))
    if newErrors > 0 then emit("FAIL Lua error while applying player auras: " .. (tostring(__ERRORS[errorsBefore + 1]):gsub("\n.*", ""))) end
    if notRestored > 0 then emit(("FAIL %d spells differ after applying and removing every player aura"):format(notRestored)) end
end

-- Equipped items: the class's tier 0 set (hotfix-only items, see hotfixItems.json), then every item with
-- effects in the data, then nothing again, which must restore the numbers.
local ARMOR_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 }
local TIER0 = { MAGE = "Magister's Regalia", PRIEST = "Vestments of the Devout", WARLOCK = "Dreadmist Raiment",
    DRUID = "Wildheart Raiment", SHAMAN = "The Elements", PALADIN = "Lightforge Armor" }
local function equip(itemIds)
    __INVENTORY = {}
    for i, itemId in ipairs(itemIds) do __INVENTORY[ARMOR_SLOTS[i]] = itemId end
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    settle()
end

local setId
for id, set in pairs(A.itemSetData or {}) do
    if set.name == TIER0[__CLASS] then setId = id end
end
if not setId then
    emit("FAIL tier 0 set " .. tostring(TIER0[__CLASS]) .. " not in the data")
else
    local setItems = {}
    for itemId, id in pairs(A.setItemData) do
        if id == setId then setItems[#setItems + 1] = itemId end
    end
    table.sort(setItems)
    local expected = 0
    for _, effect in ipairs(A.itemSetData[setId].effects) do
        if effect.need <= #setItems and effect.type == A.CONST.EFFECT_TYPE.MOD_MANA_PER_5 then expected = expected + effect.value end
    end
    local mp5Before = A.stats.mp5.val
    equip(setItems)
    runAll("with " .. TIER0[__CLASS])
    local gained = A.stats.mp5.val - mp5Before
    emit(("set: %d pieces of %s [%d] equipped, mp5 +%d from its bonuses"):format(#setItems, TIER0[__CLASS], setId, gained))
    if gained ~= expected or expected == 0 then emit(("FAIL %s gave mp5 +%d, expected +%d"):format(TIER0[__CLASS], gained, expected)) end
end

local effectItems = {}
for itemId in pairs(A.itemEffects or {}) do effectItems[#effectItems + 1] = itemId end
table.sort(effectItems)
local itemChanged = {}
for first = 1, #effectItems, #ARMOR_SLOTS do
    local batch = {}
    for i = first, math.min(first + #ARMOR_SLOTS - 1, #effectItems) do batch[#batch + 1] = effectItems[i] end
    equip(batch)
    for id, v in pairs(runAll(("with item effects %d-%d"):format(first, first + #batch - 1))) do
        if buffed[id] and math.abs(buffed[id] - v) > 1e-6 then itemChanged[id] = true end
    end
end
local changedCount = 0
for _ in pairs(itemChanged) do changedCount = changedCount + 1 end
emit(("item effects: %d items equipped in batches of %d, changed the average of %d spells"):format(#effectItems, #ARMOR_SLOTS, changedCount))

equip({})
local unequipped = runAll("items removed")
local itemsNotRestored = 0
for id, v in pairs(unequipped) do
    if buffed[id] and math.abs(buffed[id] - v) > 1e-6 then itemsNotRestored = itemsNotRestored + 1 end
end
if itemsNotRestored > 0 then emit(("FAIL %d spells differ after removing all items"):format(itemsNotRestored)) end

-- The casters' tier 1 sets, 4 pieces: "Increases damage done by your spells and effects by up to 21 when fighting
-- Demons" (or Elementals, Undead) is spell power against that creature type. It goes through the coefficient of a
-- tick instead of raising every tick by 21, and does nothing against other creatures.
do
    local SETS = { DRUID = { 2114, "Demon", 3, 24977, 1 }, MAGE = { 2098, "Elemental", 4, 10187, 1 }, PRIEST = { 2105, "Undead", 6, 10894, 1 },
        SHAMAN = { 2111, "Elemental", 4, 29228, 2 }, WARLOCK = { 2100, "Demon", 3, 25311, 1 } }
    local set = SETS[__CLASS]
    if set then
        local tierSet, typeName, typeId, spellId, effNum = unpack(set)
        local pieces = {}
        for itemId, id in pairs(A.setItemData) do
            if id == tierSet then pieces[#pieces + 1] = itemId end
        end
        table.sort(pieces)
        local function buffs(list)
            __AURAS.player = list
            __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
            settle()
        end
        local function tick(creatureType, count)
            __TARGET = { name = "Enemy", level = 60, creatureType = creatureType, class = "WARRIOR", isPlayer = false }
            __FireEvent("PLAYER_TARGET_CHANGED")
            local worn = {}
            for i = 1, count do worn[i] = pieces[i] end
            equip(worn)
            local status, cs = checkSpell(spellId)
            local e = status == "ok" and cs.effects[effNum] or {}
            return e.avg or 0, e.effectiveSpCoef or 0
        end
        buffs({})
        local bare = tick({ typeName, typeId }, 0)
        local worn, coef = tick({ typeName, typeId }, 4)
        local bareOther, wornOther = tick({ "Humanoid", 7 }, 0), tick({ "Humanoid", 7 }, 4)
        emit(("tier 1 set, 4 of %d pieces, target %s: tick of %s %.2f -> %.2f (coefficient %.4f), target Humanoid %.2f -> %.2f"):format(
            #pieces, typeName, name(spellId), bare, worn, coef, bareOther, wornOther))
        if bare <= 0 or coef <= 0 or math.abs(worn - bare - 21 * coef) > 1e-4 then emit("FAIL the tier 1 set's 4-piece bonus is not 21 spell power against its creature type") end
        if math.abs(bareOther - wornOther) > 1e-6 then emit("FAIL the tier 1 set's 4-piece bonus counts against other creature types") end
        __TARGET = nil
        __FireEvent("PLAYER_TARGET_CHANGED")
        equip({})
        buffs(auraList)
    end
end

-- Bonuses against the target's creature type, put in place at run time like an item's effect. Flat damage and spell
-- power against it raise what a spell damages it for, not heals (Swiftmend with the periodic heal it consumes,
-- potions), absorbs (Ice Barrier, Mana Shield, absorb potions) and mana. Spell power and attack power against it are
-- in the buff list of exactly the spells with a number they change.
do
    local EFFECT, FLAGS = A.CONST.EFFECT_TYPE, A.CONST.ADDON_EFFECT_FLAGS
    local NOT_DAMAGE = FLAGS.HEAL + FLAGS.ABSORB + FLAGS.MANA_RESTORE
    local BONUS, UNDEAD, HUMANOID = "Versus test", { "Undead", 6 }, { "Humanoid", 7 }
    local nuke = ({ DRUID = 25298, MAGE = 25304, PALADIN = 10314, PRIEST = 10947, SHAMAN = 15208, WARLOCK = 25307 })[__CLASS]
    local function buffs(list)
        __AURAS.player = list
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        settle()
    end
    local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-4 end

    ---Every spell's effects (a triggered spell's in its place) and whether it lists the bonus.
    local function snapshot()
        local all = {}
        for _, id in ipairs(spellIds) do
            local status, cs = checkSpell(id)
            if status == "ok" then
                local entry = { listed = false, cost = cs.effectiveCost }
                local function add(spell)
                    for _, buffName in ipairs(spell.buffs) do entry.listed = entry.listed or buffName == BONUS end
                    for _, e in ipairs(spell.effects) do
                        if e.spellData then
                            add(e.spellData)
                        else
                            entry[#entry + 1] = { avg = e.avg, modBase = e.modBase, spCoef = e.effectiveSpCoef,
                                offhand = e.offhandAttack and e.offhandAttack.avg, damage = bit.band(e.effectFlags, NOT_DAMAGE) == 0 }
                        end
                    end
                end
                add(cs)
                all[id] = entry
            end
        end
        return all
    end
    ---The same with a target of a creature type and a bonus against Undead (mask 32).
    local function against(creatureType, effectType, value)
        __TARGET = { name = "Enemy", level = 60, creatureType = creatureType, class = "WARRIOR", isPlayer = false }
        __FireEvent("PLAYER_TARGET_CHANGED")
        local effect = { type = effectType, affectMask = 32 }
        if effectType then A:ApplyAuraEffect(BONUS, effect, value, 999001, true) end
        settle()
        local all = snapshot()
        if effectType then A:RemoveAuraEffect(BONUS, effect, value, 999001, true) end
        return all
    end

    buffs({})
    local bareUndead, bareHumanoid = against(UNDEAD), against(HUMANOID)
    for _, case in ipairs({ { "flat damage", EFFECT.VERSUSMOD_FLAT_DAMAGE, 20 }, { "spell power", EFFECT.VERSUSMOD_FLAT_SPELLPOWER, 46 } }) do
        local what, effectType, value = unpack(case)
        local undead, humanoid = against(UNDEAD, effectType, value), against(HUMANOID, effectType, value)
        local notDamage, wrong, wrongPower, wrongOther, wrongListed = 0, {}, {}, {}, {}
        for id, entry in pairs(undead) do
            local damages, changed = false, false
            for i, e in ipairs(entry) do
                local before = bareUndead[id][i].avg
                damages, changed = damages or e.damage, changed or not near(e.avg, before)
                if not e.damage then
                    notDamage = notDamage + 1
                    if not near(e.avg, before) then wrong[#wrong + 1] = ("%s %.1f -> %.1f"):format(name(id), before, e.avg) end
                elseif effectType == EFFECT.VERSUSMOD_FLAT_SPELLPOWER and not near(e.avg, before + value * e.spCoef) then
                    wrongPower[#wrongPower + 1] = ("%s %.1f -> %.1f"):format(name(id), before, e.avg)
                end
                if not near(humanoid[id][i].avg, bareHumanoid[id][i].avg) then wrongOther[#wrongOther + 1] = name(id) end
            end
            local mayList = changed
            if effectType == EFFECT.VERSUSMOD_FLAT_DAMAGE then mayList = damages end
            if entry.listed ~= mayList or humanoid[id].listed then wrongListed[#wrongListed + 1] = name(id) end
        end
        table.sort(wrong)
        local before, after = bareUndead[nuke][1], undead[nuke][1]
        emit(("%d %s against Undead: %s %.1f -> %.1f; %d heals, absorbs and mana restores checked"):format(value, what, name(nuke), before.avg, after.avg, notDamage))
        if not near(after.avg, before.avg + (effectType == EFFECT.VERSUSMOD_FLAT_DAMAGE and value * after.modBase or value * after.spCoef)) or not undead[nuke].listed then
            emit(("FAIL %s against Undead isn't added to %s, or isn't listed"):format(what, name(nuke)))
        end
        if notDamage == 0 or #wrong > 0 then
            emit(("FAIL %s against Undead changes %d heals, absorbs or mana restores: %s"):format(what, #wrong, table.concat(wrong, ", ", 1, math.min(#wrong, 12))))
        end
        if #wrongListed > 0 then emit(("FAIL %s against Undead is listed for a spell that doesn't use it, or not for one that does: %d spells, %s for one"):format(what, #wrongListed, wrongListed[1])) end
        -- Rank 8 of Seal of Righteousness has no coefficient in the data, only its handler's
        if __CLASS == "PALADIN" and effectType == EFFECT.VERSUSMOD_FLAT_SPELLPOWER and not (undead[20293].listed and undead[20293][1].avg > bareUndead[20293][1].avg) then
            emit("FAIL spell power against Undead isn't added to Seal of Righteousness rank 8, or isn't listed")
        end
        if #wrongPower > 0 then emit(("FAIL %s against Undead doesn't go through the coefficient of %d spells, %s for one"):format(what, #wrongPower, wrongPower[1])) end
        if #wrongOther > 0 then emit(("FAIL %s against Undead counts against a Humanoid for %d spells, %s for one"):format(what, #wrongOther, wrongOther[1])) end
    end

    -- Attack power against a creature type (the melee tier 1 sets' 36) is in weapon hits as well, which come from the
    -- game's weapon damage without it: attack power / 14 x the weapon's own speed (1.0 in cat form, 2.5 in bear form),
    -- not the 2.6 s the character attacks with here, half for the off hand. The normalized attacks (Holy Strike,
    -- Stormstrike) had it before and count it once, with their own speed.
    do
        local ATTACK, MAUL, AP, RAGE = 6603, 9881, 36, Enum.PowerType.Rage
        local cases = ({
            PALADIN = { { "one-hander", {}, { [ATTACK] = 3.0, [20920] = 0.7 * 3.0, [407632] = 3 * 3.0 / 2.6, [10333] = 0.5 * 2.4 } } },
            SHAMAN = { { "one-hander", {}, { [ATTACK] = 3.0, [17364] = 2.4 } } },
            DRUID = { { "one-hander", {}, { [ATTACK] = 3.0 } },
                { "cat form", { 768 }, { [ATTACK] = 1.0, [9850] = 1.4, [9830] = 2, [31018] = 0.03 * 5 * 14 } },
                { "bear form", { 5487 }, { [ATTACK] = 2.5, [MAUL] = 2.5 } }, { "dire bear form", { 9634 }, { [ATTACK] = 2.5, [MAUL] = 2.5 } } },
        })[__CLASS] or { { "one-hander", {}, { [ATTACK] = 3.0 } } }
        local unitDamage = UnitDamage
        __WEAPONS[90013] = { subclass = Enum.ItemWeaponSubclass.Mace1H, low = 50, high = 90, speed = 3.0 }
        __WEAPONS[90014] = { subclass = Enum.ItemWeaponSubclass.Mace1H, low = 40, high = 70, speed = 1.8 }
        UnitDamage = function() return 100, 150, 50, 80, 0, 0, 1 end
        __POWER_COSTS[MAUL] = { { type = RAGE, cost = 10 } }
        __INVENTORY = { [16] = 90013, [17] = 90014 }
        __FireEvent("UNIT_INVENTORY_CHANGED", "player")
        __FireEvent("UNIT_DAMAGE", "player")
        for _, case in ipairs(cases) do
            local form, forms, expected = unpack(case)
            __FORMS, __FORM = forms, #forms
            __FireEvent("UPDATE_SHAPESHIFT_FORM")
            local before, beforeOther = against(UNDEAD), against(HUMANOID)
            local undead, humanoid = against(UNDEAD, EFFECT.VERSUSMOD_FLAT_ATTACKPOWER, AP), against(HUMANOID, EFFECT.VERSUSMOD_FLAT_ATTACKPOWER, AP)
            local shown = {}
            for id, speed in pairs(expected) do
                local e, was = undead[id][1], before[id][1]
                shown[#shown + 1] = ("%s %.2f -> %.2f"):format(name(id), was.avg, e.avg)
                if not near(e.avg, was.avg + AP / 14 * speed * e.modBase) then
                    emit(("FAIL %d attack power against Undead takes %s in %s from %s to %s, not %s more"):format(AP, name(id), form, was.avg, e.avg, AP / 14 * speed * e.modBase))
                end
                if not undead[id].listed then emit(("FAIL attack power against Undead isn't listed for %s in %s"):format(name(id), form)) end
            end
            table.sort(shown)
            local offhand, offhandWas = undead[ATTACK][1].offhand, before[ATTACK][1].offhand
            emit(("%d attack power against Undead, %s: %s; off hand %s -> %s"):format(AP, form, table.concat(shown, ", "), tostring(offhandWas), tostring(offhand)))
            if #forms == 0 and (not offhandWas or not near(offhand, offhandWas + AP / 14 * 1.8 * 0.5 * undead[ATTACK][1].modBase)) then
                emit(("FAIL %d attack power against Undead takes Attack's off hand from %s to %s"):format(AP, tostring(offhandWas), tostring(offhand)))
            end
            local wrongListed = {}
            for id, entry in pairs(undead) do
                local changed = false
                for i, e in ipairs(entry) do
                    changed = changed or not near(e.avg, before[id][i].avg) or not near(e.offhand or 0, before[id][i].offhand or 0)
                end
                if entry.listed ~= changed or humanoid[id].listed then wrongListed[#wrongListed + 1] = name(id) end
            end
            if #wrongListed > 0 then emit(("FAIL attack power against Undead is listed for a spell that doesn't use it, or not for one that does: %d spells, %s for one"):format(#wrongListed, wrongListed[1])) end
            if undead[nuke].listed then emit("FAIL attack power against Undead is listed for " .. name(nuke)) end
            local wrongOther = {}
            for id, entry in pairs(humanoid) do
                for i, e in ipairs(entry) do
                    if not near(e.avg, beforeOther[id][i].avg) or not near(e.offhand or 0, beforeOther[id][i].offhand or 0) then wrongOther[#wrongOther + 1] = name(id) end
                end
            end
            if #wrongOther > 0 then emit(("FAIL attack power against Undead counts against a Humanoid for %d spells, %s for one"):format(#wrongOther, wrongOther[1])) end
            if expected[MAUL] then
                -- Maul costs the rage of the hit it replaces, which is stronger too
                local gain, gainWas = undead[MAUL].cost - 10, before[MAUL].cost - 10
                if gainWas <= 0 or not near(gain / gainWas, (125 + AP / 14 * 2.5) / 125) then emit(("FAIL Maul gives up %s rage, %s with attack power against Undead"):format(gainWas, gain)) end
            end
        end
        UnitDamage = unitDamage
        __POWER_COSTS[MAUL] = nil
        __INVENTORY, __FORMS, __FORM = {}, {}, 0
        __FireEvent("UPDATE_SHAPESHIFT_FORM")
        __FireEvent("UNIT_INVENTORY_CHANGED", "player")
        __FireEvent("UNIT_DAMAGE", "player")
    end

    __TARGET = nil
    __FireEvent("PLAYER_TARGET_CHANGED")
    buffs(auraList)
end

-- Targets: a readable one, then the same target with secret identity (inside instances, in combat).
-- Secret values must be treated as unknown and never stored.
local function selectTarget(t)
    __TARGET = t
    __FireEvent("PLAYER_TARGET_CHANGED")
    settle()
end
local function targetState()
    local T = A.Target
    return ("level %s (diff %s), creature type %s, class %s, player %s"):format(tostring(T.level), tostring(T.levelDiff),
        tostring(T.creatureType), tostring(T.class), tostring(T.isPlayer))
end
local dummy = { name = "Risen Guard", level = 62, creatureType = { "Undead", 6 }, class = "WARRIOR", isPlayer = false }
selectTarget(dummy)
runAll("readable target")
emit("readable target: " .. targetState())
if A.Target.level ~= 62 or A.Target.levelDiff ~= 2 or A.Target.creatureType ~= 6 or A.Target.class ~= "WARRIOR" then
    emit("FAIL readable target not read correctly: " .. targetState())
end

dummy.secret = true
selectTarget(dummy)
runAll("secret target")
emit("secret target: " .. targetState())
for k, v in pairs(A.Target) do
    if issecretvalue(v) then emit("FAIL secret value stored in Target." .. tostring(k)) end
end
local defaultLevel = UnitLevel("player") + SpellCalc_settings.defaultTargetLvlOffset
if A.Target.level ~= defaultLevel or A.Target.creatureType ~= nil or A.Target.class ~= nil then
    emit("FAIL secret target not treated as unknown: " .. targetState())
end

-- The same target selected in combat, where its identity is secret: once combat ends with it still selected
-- and readable, it is read again.
do
    local inCombat = InCombatLockdown
    InCombatLockdown = function() return true end
    selectTarget(dummy)
    local during = targetState()
    dummy.secret = false
    InCombatLockdown = inCombat
    __FireEvent("PLAYER_REGEN_ENABLED")
    settle()
    emit(("secret target selected in combat: %s; after combat %s"):format(during, targetState()))
    if A.Target.level ~= 62 or A.Target.levelDiff ~= 2 or A.Target.creatureType ~= 6 or A.Target.class ~= "WARRIOR" then
        emit("FAIL a target selected in combat while secret is not read again after combat: " .. targetState())
    end
end

-- A level-up moves the level difference to the target and the default target level, with the event's level:
-- UnitLevel("player") can still report the old one while the event fires (here it stays 59).
do
    __PLAYER_LEVEL = 59
    __FireEvent("PLAYER_LEVEL_UP", 59)
    selectTarget(dummy)
    __FireEvent("PLAYER_LEVEL_UP", 60)
    settle()
    local withTarget = targetState()
    local targetOk = A.Target.level == 62 and A.Target.levelDiff == 2
    selectTarget(nil)
    __FireEvent("PLAYER_LEVEL_UP", 60)
    settle()
    local noTarget = targetState()
    local offset = SpellCalc_settings.defaultTargetLvlOffset
    local noTargetOk = A.Target.level == 60 + offset and A.Target.levelDiff == offset
    __PLAYER_LEVEL = 60
    emit(("level-up from 59 to 60: level 62 target %s; no target %s"):format(withTarget, noTarget))
    if not targetOk then emit("FAIL the level difference to the target doesn't follow a level-up: " .. withTarget) end
    if not noTargetOk then emit("FAIL the default target level doesn't follow a level-up: " .. noTarget) end
    if A.Target.level ~= 60 + offset then emit("FAIL the default target level isn't back at 60 after the level checks") end
end

-- Spell hit by level difference: 96% against an equal target, 83% three levels above, 11% less per level after
-- that against a creature (6% at +10), 7% less per level against a player (73% at +5), 100% four levels below
-- (the hit chance with the bonus is at most 99%).
do
    local NUKES = { DRUID = "Starfire", MAGE = "Fireball", PALADIN = "Exorcism", PRIEST = "Mind Blast", SHAMAN = "Lightning Bolt", WARLOCK = "Shadow Bolt" }
    local nuke, nukeLevel
    for _, id in ipairs(spellIds) do
        if __SPELL_NAMES[id] == NUKES[__CLASS] and (not nukeLevel or A.spellInfo[id].spellLevel > nukeLevel) then nuke, nukeLevel = id, A.spellInfo[id].spellLevel end
    end
    local function hitAgainst(level, isPlayer)
        selectTarget({ name = "Target", level = level, creatureType = { "Humanoid", 7 }, class = "WARRIOR", isPlayer = isPlayer })
        local status, cs = checkSpell(nuke)
        if status ~= "ok" then return nil end
        return cs.hitChanceBase, cs.hitChance
    end
    local got = { hitAgainst(60, false), hitAgainst(63, false), hitAgainst(70, false), hitAgainst(65, true), hitAgainst(50, false) }
    local _, lowFull = hitAgainst(50, false)
    selectTarget(nil)
    emit(("spell hit: %s against level 60, 63, 70, a level 65 player and level 50: %s (%s with the bonus)"):format(name(nuke), table.concat({ tostring(got[1]),
        tostring(got[2]), tostring(got[3]), tostring(got[4]), tostring(got[5]) }, ", "), tostring(lowFull)))
    local want = { 96, 83, 6, 73, 100 }
    for i = 1, #want do
        if got[i] ~= want[i] then emit("FAIL spell hit chances by level difference aren't 96, 83, 6, 73 and 100") break end
    end
    if lowFull ~= 99 then emit("FAIL the spell hit chance isn't capped at 99%") end
end

-- Hit from gear is hit rating, which only the game's rating calls report (10 rating are 1%): it raises the hit chance of
-- spells and of melee attacks, here against a level 63 target and below the caps. Hit from auras (Devilsaur Armor's 2%
-- for 2 pieces) adds to it once, although the game's hit modifier calls report that as well. While the rating is secret or
-- refused the value stays, and it is read again afterwards. Where the game doesn't convert the rating the addon does,
-- and a client without the calls raises no error. The stat window shows the total.
do
    local NUKES = { DRUID = 25298, MAGE = 25306, PALADIN = 10314, PRIEST = 10947, SHAMAN = 15208, WARLOCK = 25307 }
    local MELEE = { DRUID = 9850, PALADIN = 6603, SHAMAN = 17364 }
    local nuke, melee = NUKES[__CLASS], MELEE[__CLASS]
    local errorsBefore = #__ERRORS
    local function rate(meleeRating, spellRating, event)
        __HIT_RATING = { [CR_HIT_MELEE] = meleeRating, [CR_HIT_RANGED] = meleeRating, [CR_HIT_SPELL] = spellRating }
        __FireEvent(event or "COMBAT_RATING_UPDATE", "player")
        settle()
    end
    local function chance(id)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return 0, 0 end
        return cs.hitChance, cs.effects[1].avgAfterMitigation
    end
    local function buffs(list)
        __AURAS.player = list
        __FireEvent("UNIT_AURA", "player", { isFullUpdate = true })
        settle()
    end
    buffs({}) -- some of them give hit
    selectTarget({ name = "Boss", level = 63, creatureType = { "Humanoid", 7 }, class = "WARRIOR", isPlayer = false })
    local meleeBefore, spellBefore = A.stats.hitBonus.val, A.stats.hitBonusSpell.val
    local function expect(what, meleeHit, spellHit)
        local m, s = A.stats.hitBonus.val, A.stats.hitBonusSpell.val
        if issecretvalue(m) or issecretvalue(s) or math.abs(m - meleeBefore - meleeHit) > 1e-6 or math.abs(s - spellBefore - spellHit) > 1e-6 then
            emit(("FAIL %s: melee hit %s -> %s and spell hit %s -> %s, expected %s and %s more"):format(what, tostring(meleeBefore), tostring(m),
                tostring(spellBefore), tostring(s), meleeHit, spellHit))
        end
    end

    local nukeHit, nukeAvg = chance(nuke)
    local meleeHit, meleeAvg = chance(melee or 6603)
    rate(10, 15)
    __FireEvent("COMBAT_RATING_UPDATE") -- the same rating again adds nothing
    settle()
    expect("10 melee and 15 spell hit rating", 1, 1.5)
    local nukeRated, nukeAvgRated = chance(nuke)
    local meleeRated, meleeAvgRated = chance(melee or 6603)
    emit(("hit rating, level 63 target: %s %.1f%% -> %.1f%% (average %.1f -> %.1f) with 15 rating; %s %.1f%% -> %.1f%% (%.1f -> %.1f) with 10"):format(
        name(nuke), nukeHit, nukeRated, nukeAvg, nukeAvgRated, name(melee or 6603), meleeHit, meleeRated, meleeAvg, meleeAvgRated))
    if nukeRated >= 99 or math.abs(nukeRated - nukeHit - 1.5) > 1e-6 or nukeAvgRated <= nukeAvg then
        emit(("FAIL 15 hit rating don't raise the hit chance of %s by 1.5%%"):format(name(nuke)))
    end
    if melee and (meleeRated >= 100 or math.abs(meleeRated - meleeHit - 1) > 1e-6 or meleeAvgRated <= meleeAvg) then
        emit(("FAIL 10 hit rating don't raise the hit chance of %s by 1%%"):format(name(melee)))
    end

    -- Two pieces of Devilsaur Armor, which bring a little rating too; only the inventory event fires
    __HIT_MODIFIER = 2
    __INVENTORY = { [7] = 15062, [10] = 15063 }
    rate(20, 30, "UNIT_INVENTORY_CHANGED")
    expect("20 melee and 30 spell hit rating with a set's 2% hit", 4, 5)
    local window, texts = SpellCalcStatScreen, {}
    local function collect(object)
        for _, child in ipairs(object.__children) do
            if child.__kind == "FontString" then texts[#texts + 1] = child:GetText():gsub("|c%x%x%x%x%x%x%x%x", "") end
            collect(child)
        end
    end
    window:GetScript("OnShow")(window)
    window:GetScript("OnUpdate")(window, 1)
    window:GetScript("OnHide")(window)
    collect(window)
    local function shown(label, value)
        for _, text in ipairs(texts) do
            if text == ("%s: %s%%"):format(label, math.floor(value * 100 + 0.5) / 100) then return true end
        end
    end
    if not shown("Spell +hit", spellBefore + 5) or not shown("Melle/Ranged +hit", meleeBefore + 4) then emit("FAIL the stat window doesn't show the hit chance from rating and auras") end
    __HIT_MODIFIER = 0
    __INVENTORY = {}
    rate(20, 30, "UNIT_INVENTORY_CHANGED")
    expect("20 melee and 30 spell hit rating after taking the set off", 2, 3)

    local getBonus, getRating, map = GetCombatRatingBonus, GetCombatRating, Enum.AddOnRestrictionType.Map
    __STATS_SECRET, GetCombatRating = true, nil -- without the rating, which would keep the value too
    rate(40, 50)
    expect("hit rating changed while secret", 2, 3)
    __STATS_SECRET, GetCombatRating = false, getRating
    __TickOnUpdate(60, 0.1)
    settle()
    expect("40 melee and 50 spell hit rating once readable", 4, 5)

    __RESTRICTIONS[map], __RESTRICTION_HIDES = true, false
    GetCombatRatingBonus = function() error("refused") end
    rate(10, 10)
    expect("hit rating changed while the read is refused", 4, 5)
    GetCombatRatingBonus = getBonus
    __RESTRICTIONS, __RESTRICTION_HIDES = {}, true
    __FireEvent("ADDON_RESTRICTION_STATE_CHANGED", map, Enum.AddOnRestrictionState.Inactive)
    settle()
    expect("10 hit rating once the read works", 1, 1)

    GetCombatRatingBonus = function() return 0 end
    rate(12, 22)
    expect("12 melee and 22 spell hit rating the game doesn't convert", 1.2, 2.2)
    __STATS_SECRET = true
    rate(40, 50)
    expect("a rating the game doesn't convert changed while secret", 1.2, 2.2)
    __STATS_SECRET = false
    GetCombatRatingBonus = nil
    rate(30, 30)
    expect("30 hit rating without GetCombatRatingBonus", 3, 3)
    GetCombatRating = nil
    rate(30, 30)
    expect("hit rating without either call", 0, 0)
    GetCombatRatingBonus, GetCombatRating = getBonus, getRating
    __MISSING_GLOBALS.GetCombatRatingBonus, __MISSING_GLOBALS.GetCombatRating = nil, nil

    -- The 99% cap comes before the resists of a binary spell: rating above it doesn't make up for them.
    local binary = ({ MAGE = 25304, PRIEST = 18807, SHAMAN = 10473, WARLOCK = 17926 })[__CLASS]
    if binary then
        local got, averages, ok = {}, {}, true
        for i, rating in ipairs({ 0, 200, 400 }) do
            rate(rating, rating)
            local status, cs = checkSpell(binary)
            if status ~= "ok" or cs.avgResist <= 0 then ok = false break end
            local capped = math.min(99, cs.hitChanceBase + cs.hitChanceBonus)
            averages[i] = cs.effects[1].avgAfterMitigation
            got[i] = ("%.2f%% (average %.1f)"):format(cs.hitChance, averages[i])
            if math.abs(cs.hitChance - capped * (1 - cs.avgResist)) > 1e-6 or math.abs(cs.hitChanceBinaryLoss - capped * cs.avgResist) > 1e-6 then ok = false end
        end
        emit(("binary spell, level 63 target: %s hits %s with 0, 200 and 400 rating"):format(name(binary), table.concat(got, ", ")))
        if not ok or averages[2] <= averages[1] or math.abs(averages[3] - averages[2]) > 1e-6 then
            emit(("FAIL the resists of %s don't come off the hit chance capped at 99%%"):format(name(binary)))
        end
    end

    rate(0, 0)
    expect("no hit rating", 0, 0)
    selectTarget(nil)
    buffs(auraList)
    local newErrors = #__ERRORS - errorsBefore
    if newErrors > 0 then emit("FAIL hit rating raises an error: " .. (tostring(__ERRORS[errorsBefore + 1]):gsub("\n.*", ""))) end
end

-- A secret shapeshift form (combat restrictions): no error, the stance read before stays while the form is
-- secret (cat form, though the character went into bear form meanwhile), and the form is read again after combat.
do
    local form = GetShapeshiftForm
    local STANCE = A.CONST.STANCE_MASK
    __FORMS, __FORM = { 5487, 768 }, 2 -- bear and cat form, in cat form
    __FireEvent("UPDATE_SHAPESHIFT_FORM")
    settle()
    local before = A.GetCurrentStance()
    local errorsBefore = #__ERRORS
    GetShapeshiftForm = function() return __Secret(form()) end
    __FORM = 1
    __FireEvent("UPDATE_SHAPESHIFT_FORM")
    settle()
    local during = A.GetCurrentStance()
    local newErrors = #__ERRORS - errorsBefore
    GetShapeshiftForm = form
    __FireEvent("PLAYER_REGEN_ENABLED")
    settle()
    local after = A.GetCurrentStance()
    __FORMS, __FORM = {}, 0
    __FireEvent("UPDATE_SHAPESHIFT_FORM")
    settle()
    emit(("secret shapeshift form: %d Lua errors; stance %s in cat form, %s while the form is secret, %s after combat in bear form"):format(
        newErrors, tostring(before), tostring(during), tostring(after)))
    if newErrors > 0 then emit("FAIL a secret shapeshift form raises an error: " .. (tostring(__ERRORS[errorsBefore + 1]):gsub("\n.*", ""))) end
    if before ~= STANCE.CAT or during ~= STANCE.CAT or after ~= STANCE.BEAR then
        emit("FAIL the stance doesn't stay while the shapeshift form is secret, or isn't read again after combat")
    end
end

-- A Mythic+ run: an addon restriction outside combat. Auras and stats turn secret and the aura API raises
-- an error. The addon must keep its last snapshot, then resync when the restriction lifts, without
-- combat ending.
local CHALLENGE = Enum.AddOnRestrictionType.ChallengeMode
-- Brilliant Mana Oil on the weapon: its mp5 comes from the enchant data, and its ID comes back secret while
-- restricted.
-- A temporary enchant is no aura on Forever: no UNIT_AURA comes with it, the weapon enchant and inventory events do.
local mp5BeforeOil = A.stats.mp5.val
__ENCHANT = 2629
__FireEvent("WEAPON_ENCHANT_CHANGED")
settle()
local oilMp5 = A.enchantData[2629] and A.enchantData[2629].value or 0
emit(("weapon enchant: Brilliant Mana Oil gives mp5 +%d (enchant data says %d)"):format(A.stats.mp5.val - mp5BeforeOil, oilMp5))
if oilMp5 == 0 or math.abs(A.stats.mp5.val - mp5BeforeOil - oilMp5) > 1e-6 then emit("FAIL the weapon enchant did not apply its mp5") end
__ENCHANT = false
__FireEvent("UNIT_INVENTORY_CHANGED", "player")
settle()
if math.abs(A.stats.mp5.val - mp5BeforeOil) > 1e-6 then emit("FAIL the weapon enchant's mp5 stays after it ran out") end
__ENCHANT = 2629
__FireEvent("WEAPON_ENCHANT_CHANGED")
settle()

-- Maximum mana that changes without a stat change (a flask), and spell crit that follows Intellect.
do
    local maxPower, critChance = UnitPowerMax, GetSpellCritChance
    UnitPowerMax = function() return 7000 end
    __FireEvent("UNIT_MAXPOWER", "player", "MANA")
    settle()
    local manaMax = A.stats.manaMax
    GetSpellCritChance = function() return 9.5 end
    __FireEvent("UNIT_STATS", "player")
    settle()
    local spellCrit = A.stats.spellCrit[2]
    UnitPowerMax, GetSpellCritChance = maxPower, critChance
    __FireEvent("UNIT_MAXPOWER", "player", "MANA")
    __FireEvent("UNIT_STATS", "player")
    settle()
    emit(("max mana %s after UNIT_MAXPOWER (7000 reported), spell crit %s after UNIT_STATS (9.5 reported)"):format(tostring(manaMax), tostring(spellCrit)))
    if manaMax ~= 7000 then emit("FAIL maximum mana isn't read again on UNIT_MAXPOWER") end
    if spellCrit ~= 9.5 then emit("FAIL spell crit isn't read again on UNIT_STATS") end
    if A.stats.manaMax ~= 5000 or A.stats.spellCrit[2] ~= 8.5 then emit("FAIL maximum mana or spell crit not back to the stub's values") end
end
local beforeRestriction = runAll("before restriction")
__RESTRICTIONS[CHALLENGE] = true
__FireEvent("ADDON_RESTRICTION_STATE_CHANGED", CHALLENGE, Enum.AddOnRestrictionState.Active)
__FireEvent("UNIT_AURA", "player") -- the enchant ID comes back secret now
__AURAS.player = {} -- the buffs run out meanwhile
__ENCHANT = false   -- and so does the oil
for _, event in ipairs({ "UNIT_AURA", "UNIT_STATS", "SPELL_POWER_CHANGED", "COMBAT_RATING_UPDATE", "UNIT_ATTACK_POWER" }) do
    __FireEvent(event, "player")
end
settle()
local underRestriction = runAll("restricted (Mythic+)")
local changedUnder = 0
for id, v in pairs(underRestriction) do
    if beforeRestriction[id] and math.abs(beforeRestriction[id] - v) > 1e-6 then changedUnder = changedUnder + 1 end
end
__RESTRICTIONS = {}
__FireEvent("ADDON_RESTRICTION_STATE_CHANGED", CHALLENGE, Enum.AddOnRestrictionState.Inactive)
settle()
local lifted = runAll("restriction lifted")
if math.abs(A.stats.mp5.val - mp5NoBuffs) > 1e-6 then emit(("FAIL mp5 is %d after the oil and buffs ran out, expected %d"):format(A.stats.mp5.val, mp5NoBuffs)) end
local notResynced = 0
for id, v in pairs(lifted) do
    if cleared[id] and math.abs(cleared[id] - v) > 1e-6 then notResynced = notResynced + 1 end
end
emit(("restriction: %d spells changed while restricted, %d differ from the unbuffed numbers after it lifted"):format(changedUnder, notResynced))
if changedUnder > 0 then emit("FAIL numbers changed while restricted instead of keeping the last snapshot") end
if notResynced > 0 then emit("FAIL no resync after the restriction lifted (buffs that ran out still count)") end

-- Stats that come back secret while no restriction is reported (the restriction state lagging behind the
-- values): the read must keep the old values rather than store 0, and happen again once a restriction clears.
do
    local watched = {
        { "spell power", function() return A.stats.spellPower[2] end },
        { "spell crit", function() return A.stats.spellCrit[2] end },
        { "healing", function() return A.stats.spellHealing end },
        { "attack power", function() return A.stats.attackPower end },
        { "max mana", function() return A.stats.manaMax end },
        { "spirit regen", function() return A.stats.manaRegBase end },
        { "melee damage", function() return A.stats.attackDmg.mainhand.max end },
        { "attack speed", function() return A.stats.attackSpeed.mainhand end },
        { "weapon skill", function() return A.stats.attack.mainhand end },
    }
    local before = {}
    for i, w in ipairs(watched) do before[i] = w[2]() end
    __STATS_SECRET = true
    __SPELL_POWER = 450 -- changes while the addon cannot read it
    __SKILL_RANKS[162] = 305 -- unarmed, likewise
    for _, event in ipairs({ "SPELL_POWER_CHANGED", "UNIT_STATS", "PLAYER_DAMAGE_DONE_MODS", "UNIT_ATTACK_POWER",
        "UNIT_RANGED_ATTACK_POWER", "UNIT_DAMAGE", "UNIT_RANGEDDAMAGE", "UNIT_ATTACK_SPEED", "UNIT_ATTACK", "SKILL_LINES_CHANGED", "UNIT_AURA" }) do
        __FireEvent(event, "player")
    end
    settle()
    local kept = 0
    for i, w in ipairs(watched) do
        local v = w[2]()
        if v == before[i] and not issecretvalue(v) then
            kept = kept + 1
        else
            emit(("FAIL %s became %s while the API returned secret values (was %s)"):format(w[1], tostring(v), tostring(before[i])))
        end
    end
    __STATS_SECRET = false
    __FireEvent("ADDON_RESTRICTION_STATE_CHANGED", Enum.AddOnRestrictionType.Combat, Enum.AddOnRestrictionState.Inactive)
    settle()
    local after, skillAfter = A.stats.spellPower[2], A.stats.attack.mainhand
    emit(("secret stats without a restriction: %d of %d values kept; spell power %s, weapon skill %s once a restriction state cleared (450 and 305 meanwhile)")
        :format(kept, #watched, tostring(after), tostring(skillAfter)))
    if after ~= 450 or skillAfter ~= 305 then emit("FAIL stats not re-read once the restriction state cleared") end
    __SPELL_POWER = 400
    __SKILL_RANKS[162] = nil
    __FireEvent("SPELL_POWER_CHANGED")
    __FireEvent("SKILL_LINES_CHANGED")
    settle()

    -- The same, but no restriction state changes and no fight ends: the retry every 5 seconds reads it again.
    local probe = sampleIds[1] or spellIds[1]
    local function avgOf(id)
        local status, cs = checkSpell(id)
        return status == "ok" and cs.effects[1].avgCombined or nil
    end
    local avgBefore, healingBefore = avgOf(probe), __SPELL_HEALING
    __STATS_SECRET = true
    __SPELL_POWER, __SPELL_HEALING = 460, healingBefore + 60
    __FireEvent("SPELL_POWER_CHANGED")
    settle()
    local spSecret = A.stats.spellPower[2]
    __STATS_SECRET = false
    __TickOnUpdate(60, 0.1)
    settle()
    local spRetried, avgRetried = A.stats.spellPower[2], avgOf(probe)
    emit(("secret stats, no event afterwards: spell power %s while secret, %s after the retry (460 meanwhile); %s %s -> %s"):format(
        tostring(spSecret), tostring(spRetried), name(probe), tostring(avgBefore), tostring(avgRetried)))
    if spSecret ~= 400 or spRetried ~= 460 or not avgBefore or avgRetried == avgBefore then
        emit("FAIL the retry every few seconds doesn't read stats that came back secret without a restriction")
    end
    __SPELL_POWER, __SPELL_HEALING = 400, healingBefore
    __FireEvent("SPELL_POWER_CHANGED")
    __FireEvent("PLAYER_DAMAGE_DONE_MODS", "player")
    settle()
    if A.stats.spellHealing ~= healingBefore then emit("FAIL healing power isn't back at the stub's value after the retry check") end
end

-- Spell costs and cast times that come back secret (resource values may be hidden in combat): a spell keeps the
-- cost it was last calculated with, one calculated for the first time gets its rank's mana cost from the data, and
-- a secret cast time raises no error.
do
    local probe
    for _, id in ipairs(sampleIds) do
        local info = A.spellInfo[id]
        if not probe and info.baseCost and info.school ~= A.CONST.SCHOOL.PHYSICAL then probe = id end
    end
    local function costs(id)
        local status, cs = checkSpell(id)
        if status ~= "ok" then return { status = status .. ": " .. (tostring(cs):gsub("\n.*", "")) } end
        return { status = status, baseCost = cs.baseCost, cost = cs.effectiveCost, casts = cs.castingData.castsToOom, costType = cs.costType }
    end
    local getCost, getInfo = C_Spell.GetSpellPowerCost, C_Spell.GetSpellInfo
    local before = costs(probe)
    C_Spell.GetSpellPowerCost = function(...)
        local list = getCost(...)
        for _, entry in ipairs(list or {}) do entry.cost, entry.type = __Secret(entry.cost), __Secret(entry.type) end
        return list
    end
    A:TriggerUpdate()
    settle()
    local secretCost = costs(probe)
    local FRESH = 99999903 -- a copy of the probe's data, calculated for the first time
    A.spellInfo[FRESH] = A.spellInfo[probe]
    local fresh = costs(FRESH)
    A.spellInfo[FRESH] = nil
    C_Spell.GetSpellPowerCost = getCost
    C_Spell.GetSpellInfo = function(...)
        local info = getInfo(...)
        if info then info.castTime = __Secret(info.castTime) end
        return info
    end
    A:TriggerUpdate()
    settle()
    local secretCast = costs(probe)
    C_Spell.GetSpellInfo = getInfo
    A:TriggerUpdate()
    settle()
    emit(("secret spell costs: %s costs %s (%s casts), %s while its cost is secret, %s calculated for the first time; %s with a secret cast time"):format(
        name(probe), tostring(before.cost), tostring(before.casts), tostring(secretCost.cost), tostring(fresh.baseCost), secretCast.status))
    if not before.cost or before.cost <= 0 or secretCost.cost ~= before.cost or secretCost.casts ~= before.casts then
        emit("FAIL a spell doesn't keep its last cost while the cost is secret: " .. tostring(secretCost.cost or secretCost.status))
    end
    if fresh.baseCost ~= A.spellInfo[probe].baseCost or fresh.costType ~= Enum.PowerType.Mana then
        emit("FAIL a spell calculated while its cost is secret doesn't get its rank's mana cost from the data: " .. tostring(fresh.baseCost or fresh.status))
    end
    if secretCast.status ~= "ok" then emit("FAIL a secret cast time breaks the calculation: " .. secretCast.status) end
end

-- Equipment and action slot reads that come back secret (not known to happen on the client): no error, and the
-- addon keeps what it had (the weapon, the spell a button shows) instead of a secret or nothing.
do
    local abv = A.ActionBarValues
    local spellA, spellB = sampleIds[1], sampleIds[2] or spellIds[1]
    __WEAPONS[90011] = { subclass = Enum.ItemWeaponSubclass.Mace2H, low = 100, high = 150, speed = 3.0 }
    __WEAPONS[90012] = { subclass = Enum.ItemWeaponSubclass.Sword1H, low = 50, high = 90, speed = 2.4 }
    __SKILL_RANKS[160] = 295
    __INVENTORY = { [16] = 90011 }
    __DURABILITY[16] = { 100, 100 }
    -- What the button shows for spell B, which is put on it during the fight
    __ACTION_SLOTS[1] = spellB
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 1)
    __TickOnUpdate(50, 0.1)
    local textB = abv:GetSlotText(1)
    __ACTION_SLOTS[1] = spellA
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 1)
    __TickOnUpdate(50, 0.1)
    settle()
    local before = { text = abv:GetSlotText(1), skill = A.stats.attack.mainhand, speed = A.stats.baseAttackSpeed.mainhand }
    local errorsBefore = #__ERRORS
    -- Another weapon and another spell meanwhile, which the addon can't read
    __SLOTS_SECRET = true
    __INVENTORY = { [16] = 90012 }
    __ACTION_SLOTS[1] = spellB
    for _, event in ipairs({ "UNIT_INVENTORY_CHANGED", "UPDATE_INVENTORY_DURABILITY", "ACTIONBAR_SLOT_CHANGED", "UPDATE_MACROS", "SKILL_LINES_CHANGED" }) do
        __FireEvent(event, event == "ACTIONBAR_SLOT_CHANGED" and 0 or "player")
    end
    __TickOnUpdate(50, 0.1)
    settle()
    tooltipFor(spellA)
    local during = { text = abv:GetSlotText(1), skill = A.stats.attack.mainhand, speed = A.stats.baseAttackSpeed.mainhand }
    local newErrors = #__ERRORS - errorsBefore
    -- Readable again after the fight: the new weapon is read (one-handed swords at 290)
    __SLOTS_SECRET = false
    __SKILL_RANKS[43] = 290
    __FireEvent("PLAYER_REGEN_ENABLED")
    settle()
    __TickOnUpdate(50, 0.1)
    local after = { skill = A.stats.attack.mainhand, speed = A.stats.baseAttackSpeed.mainhand, text = abv:GetSlotText(1) }
    __INVENTORY, __DURABILITY[16] = {}, nil
    __ACTION_SLOTS[1] = nil
    __SKILL_RANKS[160], __SKILL_RANKS[43] = nil, nil
    __FireEvent("UNIT_INVENTORY_CHANGED", "player")
    __FireEvent("ACTIONBAR_SLOT_CHANGED", 0)
    __TickOnUpdate(50, 0.1)
    settle()
    emit(("secret slots: %d Lua errors; button text %s (was %s), weapon skill %s (was %s), weapon speed %s (was %s); after the fight skill %s, speed %s"):format(newErrors,
        tostring(during.text), tostring(before.text), tostring(during.skill), tostring(before.skill), tostring(during.speed), tostring(before.speed),
        tostring(after.skill), tostring(after.speed)))
    if newErrors > 0 then emit("FAIL secret equipment or action slots raise an error: " .. (tostring(__ERRORS[errorsBefore + 1]):gsub("\n.*", ""))) end
    if during.text ~= before.text or during.skill ~= before.skill or during.speed ~= before.speed then
        emit("FAIL secret equipment or action slots don't keep what was read before")
    end
    if after.skill ~= 290 or after.speed ~= 2.4 then emit("FAIL the weapon changed while equipment was secret isn't read after the fight") end
    emit(("secret slots: button text %s after the fight (spell B shows %s)"):format(tostring(after.text), tostring(textB)))
    if not textB or textB == "" or textB == before.text or after.text ~= textB then
        emit("FAIL the spell put on a button while action slots were secret isn't shown after the fight")
    end
    for _, t in ipairs({ A.stats.attack, A.stats.baseAttackSpeed }) do
        for k, v in pairs(t) do if issecretvalue(v) then emit("FAIL secret value stored in the stats: " .. tostring(k)) end end
    end
end
__AURAS.player = auraList

return table.concat(out, "\n")
