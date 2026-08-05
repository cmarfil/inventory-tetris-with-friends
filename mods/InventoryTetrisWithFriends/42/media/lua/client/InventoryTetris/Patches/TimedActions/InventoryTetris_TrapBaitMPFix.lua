--[[
    Trap bait fix - "Inventory Tetris with friends"
    ================================================

    THE SYMPTOM
    Right-click a trap on the ground -> Add Bait -> pick an item. Nothing
    happens. No animation, no item consumed, no error anywhere.

    TWO BUGS STACKED. Fixing only the first turns "nothing happens" into
    "20 second animation, then nothing happens", so both are handled here.

    ------------------------------------------------------------------
    BUG 1 - the menu and the action disagree (Inventory Tetris, upstream)

    Notloc's ISTrapMenu_allow_food_from_backpacks.lua widens the submenu with

        ItemUtil.forEachItemOnPlayer(playerObj, cb, true)
                                                    ^ ignoreMainInventory

    so it lists bait held in EQUIPPED BAGS (vanilla already covers the main
    inventory). It then hands those items to the untouched vanilla
    ISTrapMenu.onAddBait, which queues ISAddBaitAction. And that action says:

        -- vanilla shared/Traps/TimedActions/ISAddBaitAction.lua:5-8
        return self.trap:getIsoObject() ~= nil
           and self.character:getInventory():contains(self.bait)

    contains() on getInventory() is NOT recursive: main container only. Bait
    in a bag fails it, ISTimedActionQueue drops the action, and nothing is
    logged. Present in Notloc's original and in every fork.

    ------------------------------------------------------------------
    BUG 2 - complete() cannot run on a multiplayer client (vanilla B42.20)

    server/Traps/STrapSystem.lua line 1 is literally:

        if isClient() then return end

    and the STrapSystem global is defined AFTER it, so on an MP client it is
    nil. But ISAddBaitAction:complete() line 45 does, unconditionally:

        local trap = STrapSystem.instance:getLuaObjectAt(...)

    Compare vanilla's own onCheckTrap (server/Traps/ISUI/ISTrapMenu.lua:104):

        if isClient() then
            CTrapSystem.instance:sendCommand(player, 'checkTrap', args)
        else
            ...
        end

    onAddBait has no such branch. The server-side command already exists and
    nothing in vanilla ever calls it: Commands.addBait in
    server/Traps/trappingCommands.lua:54, keys x/y/z/bait/age/baitAmountMulti.

    This is a vanilla multiplayer bug. ISRemoveBaitAction and
    ISRemoveTrapAction index STrapSystem the same way and are broken too;
    they are out of scope here.

    ------------------------------------------------------------------
    WHY NOT TRANSFER THE BAIT INSTEAD

    The other option was to queue a transfer of the bait into the main
    inventory first, the way vanilla does for fishing nets
    (server/Fishing/BuildingObjects/FishingNet.lua:7, transferIfNeeded).
    Rejected: that re-enters ISInventoryTransferAction:isValid(), which is
    exactly what silently broke reading and crafting in this mod. It would
    also relocate the bait into the player's grid as a visible side effect,
    and it only works today thanks to our own isPlayerInv exemption.

    This file lives in client/ on purpose: the timed action queue only runs
    on clients and in singleplayer, so the dedicated server's copy of
    ISAddBaitAction is left untouched.
]]

local ItemUtil = require("Notloc/ItemUtil")

local TAG = "[TrapBaitFix]"

local function safe(default, fn)
    local ok, res = pcall(fn)
    if ok then return res end
    return default
end

--- Find the bait wherever the player is actually carrying it.
--- Identity first, then by ID: in multiplayer the server can re-sync an item
--- under a fresh reference between the click and the action running. Vanilla
--- hits the same hazard in ISAddBaitToFishNetAction (containsID under
--- isClient), and our own ClothingWearMPFix documents it.
local function resolveBait(character, bait)
    if not character or not bait then return nil end

    local inv = safe(nil, function() return character:getInventory() end)
    if not inv then return nil end

    -- Vanilla path: already loose in the main container.
    if safe(false, function() return inv:contains(bait) end) then
        return bait
    end

    -- getItemById() DOES search nested containers: verified live with bait
    -- inside a bag inside another bag, where contains() was false and
    -- getItemById() found it. Note there is no getItemByIdRecurse() on
    -- ItemContainer -- calling it throws "Object tried to call nil".
    local id = safe(nil, function() return bait:getID() end)
    if id then
        local direct = safe(nil, function() return inv:getItemById(id) end)
        if direct then return direct end
    end

    -- Last resort: the containers Inventory Tetris actually shows on the
    -- player. Same helper the menu patch uses, so if the option was offered
    -- this will find it.
    local playerObj = safe(nil, function()
        return getSpecificPlayer(character:getPlayerNum())
    end)
    if not playerObj then return nil end

    local found = nil
    safe(nil, function()
        ItemUtil.forEachItemOnPlayer(playerObj, function(candidate)
            if found or not candidate then return end
            if candidate == bait then
                found = candidate
            elseif id and safe(nil, function() return candidate:getID() end) == id then
                found = candidate
            end
        end)
    end)
    return found
end

Events.OnGameStart.Add(function()
    pcall(require, "Traps/TimedActions/ISAddBaitAction")

    if not ISAddBaitAction then
        print(TAG .. " ISAddBaitAction not found. Patch NOT applied.")
        return
    end
    if ISAddBaitAction.__trapBaitFixApplied then return end
    ISAddBaitAction.__trapBaitFixApplied = true

    ------------------------------------------------------------------ BUG 1
    ---@diagnostic disable-next-line: duplicate-set-field
    function ISAddBaitAction:isValid()
        self.trap:updateFromIsoObject()
        if self.trap:getIsoObject() == nil then return false end

        local resolved = resolveBait(self.character, self.bait)
        if not resolved then return false end

        -- Keep the reference fresh so complete() works on a live item.
        self.bait = resolved
        return true
    end

    ------------------------------------------------------------------ BUG 2
    local og_complete = ISAddBaitAction.complete

    ---@diagnostic disable-next-line: duplicate-set-field
    function ISAddBaitAction:complete()
        -- Singleplayer: STrapSystem exists, vanilla is correct, don't touch it.
        if not isClient() then
            return og_complete(self)
        end

        local bait = self.bait
        if not bait then return false end

        -- Same arithmetic as vanilla, kept verbatim so bait strength matches.
        local baitAmountMulti = bait:getHungChange()
        bait:multiplyFoodValues(1.0 - math.min(-0.05 / bait:getHungChange(), 1.0))
        local useAndSync = bait:getHungerChange() > -0.01
        baitAmountMulti = math.min(baitAmountMulti - bait:getHungChange(), 0)

        if not CTrapSystem or not CTrapSystem.instance then
            print(TAG .. " CTrapSystem unavailable, cannot bait trap.")
            return false
        end

        CTrapSystem.instance:sendCommand(self.character, 'addBait', {
            x = self.trap.x,
            y = self.trap.y,
            z = self.trap.z,
            bait = bait:getFullType(),
            age = bait:getAge(),
            baitAmountMulti = baitAmountMulti,
        })

        if useAndSync then bait:UseAndSync() end

        return true
    end

    print(TAG .. " applied (bait from bags + multiplayer trap command).")
end)
