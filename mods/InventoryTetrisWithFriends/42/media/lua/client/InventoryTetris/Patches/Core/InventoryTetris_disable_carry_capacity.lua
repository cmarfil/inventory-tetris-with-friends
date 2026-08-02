local TetrisContainerData = require("InventoryTetris/Data/TetrisContainerData")

-- This patch disables the carry weight capacity check for all containers except for the player's main inventory.
-- This implementation avoids lasting changes to the container's capacity by temporarily setting it to a very high value during the check.
---@diagnostic disable: duplicate-set-field

local function isPlayerInv(container)
    local player1 = getSpecificPlayer(0)
    local player2 = getSpecificPlayer(1)
    local player3 = getSpecificPlayer(2)
    local player4 = getSpecificPlayer(3)

    local inv1 = player1 and player1:getInventory() or nil
    local inv2 = player2 and player2:getInventory() or nil
    local inv3 = player3 and player3:getInventory() or nil
    local inv4 = player4 and player4:getInventory() or nil

    return container == inv1 or container == inv2 or container == inv3 or container == inv4
end

-- Tracks the container currently wearing the capacity disguise, so it can always
-- be restored even if the normal path fails. See the ITEM LOSS FIX note below.
local _activeSpoof = nil

local Repair = _G.InventoryTetris_ContainerTypeRepair
local SPOOF_MARKER = Repair and Repair.SPOOF_MARKER or "INVENTORYTETRIS_CapacitySpoof"
local CAPACITY_SENTINEL = Repair and Repair.CAPACITY_SENTINEL or 1000000

-- Returns the ModData of the IsoObject that owns this container, if it has one.
-- World containers (crates, lockers) hang off an IsoObject; bags and the player
-- inventory do not, and cannot be corrupted the way a saved world object can.
local function getOwnerModData(container)
    local ok, modData = pcall(function()
        if container.getParent then
            local parent = container:getParent()
            if parent and parent.getModData and not instanceof(parent, "IsoGameCharacter") then
                return parent:getModData()
            end
        end
        return nil
    end)
    return ok and modData or nil
end

-- Writes the undo information into the SAME ModData the game serializes with the
-- object. If a save catches the container mid-disguise, it also catches the note
-- saying what it really was -- so the pair is always consistent and the repair
-- pass below can put it right on reload.
local function markSpoof(container, originalType, originalCapacity)
    local modData = getOwnerModData(container)
    if not modData then return end
    pcall(function()
        modData[SPOOF_MARKER] = { t = originalType, c = originalCapacity }
    end)
end

-- The container's ModData and its capacity are written by the same IsoObject.save
-- call, so a save that catches the disguise also catches the note describing it.
-- ContainerTypeRepair reads that note back on load.

local function clearSpoofMark(container)
    local modData = getOwnerModData(container)
    if not modData then return end
    pcall(function() modData[SPOOF_MARKER] = nil end)
end

local function disableCarryWeightOnContainer_restore()
    local spoof = _activeSpoof
    if not spoof then return end
    _activeSpoof = nil

    pcall(function()
        TetrisContainerData.setContainerDefinition(spoof.container, nil)
        spoof.container:setCapacity(spoof.originalCapacity)
    end)

    clearSpoofMark(spoof.container)
end

-- Watchdog. Every call above is synchronous, so this should always find nothing
-- to do. If it ever does find a container still disguised, restore it before a
-- save can catch it wearing an inflated capacity.
local _watchdogWarned = false
Events.OnTick.Add(function()
    if _activeSpoof then
        -- Once only. This runs every tick, and a repeating fault would otherwise
        -- bury the log in identical lines that say nothing the first one didn't.
        if not _watchdogWarned then
            _watchdogWarned = true
            print("[INVENTORY_TETRISP] carry-capacity spoof outlived its call, restoring container (further occurrences silent)")
        end
        disableCarryWeightOnContainer_restore()
    end
end)


-- Returns the container definition when this container is eligible to have its
-- carry-capacity check bypassed, or nil when vanilla should be left alone.
local function getBypassableContainerDef(container)
    if not container then
        return nil
    end

    -- Skip the real floor, or if the option is disabled.
    -- Player main inventory is deliberately left enforced due to vanilla fluid bugs.
    if container:getType() == "floor" or SandboxVars.InventoryTetris.EnforceCarryWeight then
        return nil
    end

    local containerDef = TetrisContainerData.getContainerDefinition(container)
    if not containerDef or containerDef.isFragile then
        return nil
    end

    return containerDef
end

-- LOOT LOSS FIX
--
-- This function used to disguise the container as the floor -- setType("floor")
-- plus a capacity change -- because vanilla's canPutIn short-circuits on
-- getType() == "floor". That made a LIVE, savable, networked world container
-- claim to be the floor for the duration of the call.
--
-- Container type is not cosmetic. In MP a world container's loot is rolled
-- lazily by RequestItemsForContainerPacket.processServer, which marks the
-- container explored BEFORE rolling, picks the distribution from
-- container:getType(), and sends the client nothing when the roll comes up
-- empty. Distributions.lua has no "floor" key. So a crate persisted mid-disguise
-- was permanently mis-rolled and permanently flagged explored: re-entering the
-- cell, loot respawn and even disabling this mod could not bring the loot back,
-- because the damage was in the save rather than in live mod code.
--
-- The type is now never touched. Only capacity is, and only where a Java
-- capacity check actually reads it -- capacity does not feed loot distribution,
-- ContainerID, or the explored/fill path, and ContainerTypeRepair can put a
-- stale one back exactly.
local function disableCarryWeightOnContainer(container, callback, ...)
    if instanceof(container, "InventoryContainer") then
        container = container:getInventory()
    end

    if not container then
        return callback(...)
    end

    local containerDef = getBypassableContainerDef(container)
    if not containerDef then
        return callback(...)
    end

    -- Re-entrancy guard. These wrappers nest -- a wrapped canPutIn can reach a
    -- wrapped hasRoomForAny on the same container -- and the capacity check is
    -- already bypassed, so just run through.
    --
    -- This also has to be airtight: the old code was protected by its own
    -- disguise, since a nested call saw type "floor" and bailed out at the top.
    -- Capacity carries no such tell, so without this an inner call would capture
    -- the sentinel as the "original" and hand it to restore, making an inflated
    -- capacity permanent.
    if _activeSpoof and _activeSpoof.container == container then
        return callback(...)
    end

    local originalCapacity = container:getCapacity()
    local originalType = container:getType()

    -- Belt and braces: never record the sentinel as an original capacity.
    if originalCapacity == CAPACITY_SENTINEL then
        return callback(...)
    end

    -- _activeSpoof records the disguise so it can always be undone, and a tick
    -- watchdog undoes it if this function somehow fails to. Calls here are
    -- synchronous, so by the next tick the spoof should already be nil.
    disableCarryWeightOnContainer_restore() -- never nest a disguise on a stale one

    _activeSpoof = {
        container = container,
        originalType = originalType,
        originalCapacity = originalCapacity,
    }

    markSpoof(container, originalType, originalCapacity)

    local okSpoof = pcall(function()
        -- Raising capacity is what actually defeats ItemContainer.hasRoomFor,
        -- which reads getEffectiveCapacity and never looks at the type.
        container:setCapacity(CAPACITY_SENTINEL)
        -- The Tetris container key is type .. "_" .. capacity, so re-register the
        -- real definition under the spoofed key for the duration of the call.
        TetrisContainerData.setContainerDefinition(container, containerDef)
    end)

    if not okSpoof then
        -- Disguise only partly applied. Undo whatever landed and run unspoofed
        -- rather than leaving a half-disguised container alive.
        disableCarryWeightOnContainer_restore()
        return callback(...)
    end

    local results = {pcall(callback, ...)}

    disableCarryWeightOnContainer_restore()

    if results[1] then
        return unpack(results, 2)
    else
        error(results[2])
    end
end

-- canPutIn is pure Lua and short-circuits on getType() == "floor" before any of
-- its other checks. That early "true" was the entire reason the container used to
-- be disguised as the floor, so answer it directly instead of mutating anything.
local function canPutInBypass(container, callback, ...)
    if instanceof(container, "InventoryContainer") then
        container = container:getInventory()
    end

    if container and getBypassableContainerDef(container) then
        return true
    end

    return callback(...)
end

-- All vanilla functions that I found that check the container's capacity
Events.OnGameStart.Add(function()
    require("ISUI/ISInventoryPane")
    local og_canPutIn_pane = ISInventoryPane.canPutIn
    function ISInventoryPane:canPutIn()
        local container = self.inventory
        return canPutInBypass(container, og_canPutIn_pane, self)
    end

    local og_update_draggedItems = ISInventoryPaneDraggedItems.update
    function ISInventoryPaneDraggedItems:update()
        -- Stronger B42.17 safety guard: prevent crash in getDropContainer when playerNum is nil (happens during Reorder Containers mod's backpack reordering)
        if not self or type(self.playerNum) ~= "number" then
            return og_update_draggedItems(self)
        end

        local container = nil
        if self.getDropContainer then
            local success, result = pcall(self.getDropContainer, self)
            if success then
                container = result
            end
        end
        return disableCarryWeightOnContainer(container, og_update_draggedItems, self)
    end

    require("ISUI/ISInventoryPage")
    local og_canPutIn_page = ISInventoryPage.canPutIn
    function ISInventoryPage:canPutIn()
        local container = self.mouseOverButton and self.mouseOverButton.inventory or nil
        return canPutInBypass(container, og_canPutIn_page, self)
    end

    require("TimedActions/ISInventoryTransferAction")
    local og_isValid = ISInventoryTransferAction.isValid
    function ISInventoryTransferAction:isValid()
        -- In MP vanilla isValid returns from inside its `if isClient() then` block,
        -- well before it reaches hasRoomFor, so there is no capacity check to
        -- bypass. Skipping the spoof here removes the most frequent and
        -- longest-lived window in which a world container could be serialized
        -- while modified.
        if isClient() then
            return og_isValid(self)
        end

        local container = self.destContainer
        return disableCarryWeightOnContainer(container, og_isValid, self)
    end

    require("ISUI/ISInventoryPaneContextMenu")
    local og_hasRoomForAny = ISInventoryPaneContextMenu.hasRoomForAny
    function ISInventoryPaneContextMenu.hasRoomForAny(playerObj, container, items)
        return disableCarryWeightOnContainer(container, og_hasRoomForAny, playerObj, container, items)
    end

    require("Foraging/ISBaseIcon")
    local og_doContextMenu = ISBaseIcon.doContextMenu
    function ISBaseIcon:doContextMenu(_context)
        local plInventory = self.character:getInventory();
        return disableCarryWeightOnContainer(plInventory, og_doContextMenu, self, _context)
    end

    -- LOAD FIX: the module path here was "ISUI/ISVehicleMenu", which does not
    -- exist. In B42 the file lives at client/Vehicles/ISUI/ISVehicleMenu.lua, so
    -- the module name is "Vehicles/ISUI/ISVehicleMenu". A failed require throws,
    -- which killed the rest of this OnGameBoot handler.
    --
    -- The require is only here to guarantee the global is loaded before we wrap
    -- it, so pcall it and fall back to the global that vanilla defines anyway.
    pcall(require, "Vehicles/ISUI/ISVehicleMenu")

    if ISVehicleMenu and ISVehicleMenu.moveItemsOnSeat then
        local og_moveItemsOnSeat = ISVehicleMenu.moveItemsOnSeat
        function ISVehicleMenu.moveItemsOnSeat(seat, newSeat, playerObj, moveThem, itemListIndex)
            local container = newSeat:getItemContainer()
            return disableCarryWeightOnContainer(container, og_moveItemsOnSeat, seat, newSeat, playerObj, moveThem, itemListIndex)
        end
    end
end)