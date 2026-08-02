-- B42.20 can expose an IsoDeadBody container to the loot pane a few frames
-- before its InventoryItems arrive from the server.  The vanilla list notices
-- the later container update; an already-created tetris model otherwise keeps
-- rendering its initial empty state until a transfer marks the container dirty.

local ItemContainerGrid = require("InventoryTetris/Model/ItemContainerGrid")

local states = {}
local tick = 0

local function isCorpseInventory(inventory)
    local parent = inventory and inventory:getParent()
    return parent and instanceof(parent, "IsoDeadBody")
end

local function itemCount(inventory)
    local items = inventory and inventory:getItems()
    return items and items:size() or 0
end

local function refreshCorpseInventory(playerNum, inventory)
    if not isCorpseInventory(inventory) then
        return
    end

    inventory:setDrawDirty(true)

    local containerGrid = ItemContainerGrid.FindInstance(inventory, playerNum)
    if containerGrid then
        containerGrid.needsImmediateRefresh = true
    end

    local lootPage = getPlayerLoot(playerNum)
    local pane = lootPage and lootPage.inventoryPane
    if pane and pane.inventory == inventory and pane.gridContainerUis
        and pane.tetrisContentPane and pane.refreshItemGrids then
        pane:refreshItemGrids(false)
    end
end

-- Vanilla raises this when a corpse/container payload is applied.  Force the
-- tetris model dirty as well instead of waiting for a user transfer.
Events.OnContainerUpdate.Add(function()
    local playerCount = getNumActivePlayers and getNumActivePlayers() or 1
    for playerNum = 0, math.max(1, playerCount) - 1 do
        local lootPage = getPlayerLoot(playerNum)
        local pane = lootPage and lootPage.inventoryPane
        local inventory = pane and pane.inventory
        if isCorpseInventory(inventory) then
            refreshCorpseInventory(playerNum, inventory)
        end
    end
end)

-- Some MP corpse payloads do not emit OnContainerUpdate.  A low-frequency
-- identity/count check catches that path without rebuilding the UI every tick.
Events.OnTick.Add(function()
    tick = tick + 1
    if tick % 10 ~= 0 then
        return
    end

    local playerCount = getNumActivePlayers and getNumActivePlayers() or 1
    for playerNum = 0, math.max(1, playerCount) - 1 do
        local lootPage = getPlayerLoot(playerNum)
        local pane = lootPage and lootPage.inventoryPane
        local inventory = pane and pane.inventory
        local state = states[playerNum]

        if isCorpseInventory(inventory) then
            local count = itemCount(inventory)
            if not state or state.inventory ~= inventory or state.count ~= count then
                states[playerNum] = { inventory = inventory, count = count }
                refreshCorpseInventory(playerNum, inventory)
            end
        elseif state then
            states[playerNum] = nil
        end
    end
end)

print("[InventoryTetrisMPPatch][CorpseRefreshFix] installed=true")
