-- Inventory Tetris MP Patch - Stale Grid / Ghost Overlay Fix
--
-- Symptom this fixes: after looting a corpse or a crate, some items visibly move
-- but their icons stay painted in the source grid, and some items refuse to move
-- at all until the container is closed and reopened.
--
-- Cause 1 - temp grids are invisible to FindInstance.
--   ItemContainerGrid keeps grids in three places: _gridCache, the live
--   inventory/loot pages, and _tempGrid. FindInstance only searches the first
--   two. ISInventoryTransferAction:transferItem cleans the source grid with:
--
--       local oldContainerGrid = ItemContainerGrid.FindInstance(srcContainer, ...)
--       if oldContainerGrid then oldContainerGrid:removeItem(item) end
--
--   When the source grid lives in _tempGrid the lookup returns nil, the stack is
--   never removed, and the grid keeps drawing an item that is no longer there.
--   Worse, GetOrCreate then builds a SECOND grid object for the same inventory,
--   so two grids hold divergent stack state for one container.
--
-- Cause 2 - no refresh is forced after a transfer completes.
--   In MP the authoritative move lands asynchronously. Grids refresh on a timer
--   (GRID_REFRESH_DELAY), so a container can render stale contents for a while.
--   Flagging both endpoints as dirty makes the next draw re-read the container.

local ItemContainerGrid = require("InventoryTetris/Model/ItemContainerGrid")

local TAG = "[InventoryTetrisMPPatch][StaleGridOverlayFix]"

---------------------------------------------------------------------------
-- Cause 1: teach FindInstance about _tempGrid
---------------------------------------------------------------------------

if not ItemContainerGrid.__mpFindInstanceTempPatched then
    ItemContainerGrid.__mpFindInstanceTempPatched = true

    local og_FindInstance = ItemContainerGrid.FindInstance

    function ItemContainerGrid.FindInstance(inventory, playerNum)
        local grid = og_FindInstance(inventory, playerNum)
        if grid then
            return grid
        end

        -- Purely additive: we only get here when the original returned nil, so
        -- no existing lookup changes meaning. This just stops GetOrCreate from
        -- forking a duplicate grid for a container that already has a temp one.
        local tempGrid = ItemContainerGrid._tempGrid and ItemContainerGrid._tempGrid[playerNum]
        if tempGrid and tempGrid.inventory == inventory then
            return tempGrid
        end

        return nil
    end

    print(TAG .. " installed=true fix=find-instance-checks-temp-grid")
end

---------------------------------------------------------------------------
-- Cause 2: force a refresh on both endpoints after a transfer
---------------------------------------------------------------------------

local function markGridDirty(container, playerNum)
    if not container then return end

    local ok, grid = pcall(ItemContainerGrid.FindInstance, container, playerNum)
    if ok and grid then
        grid.needsImmediateRefresh = true
    end
end

Events.OnGameBoot.Add(function()
    if ISInventoryTransferAction.__mpStaleGridPatched then
        return
    end
    ISInventoryTransferAction.__mpStaleGridPatched = true

    -- Runs after Inventory Tetris' own transferItem override, so the base grid
    -- bookkeeping has already happened by the time we flag anything.
    local og_transferItem = ISInventoryTransferAction.transferItem

    function ISInventoryTransferAction:transferItem(item)
        og_transferItem(self, item)

        local playerNum = self.character and self.character:getPlayerNum()
        if not playerNum then return end

        markGridDirty(self.srcContainer, playerNum)
        markGridDirty(self.destContainer, playerNum)

        -- A container that emptied out can also change size (squishable bags),
        -- so nudge the parent grid too.
        local containingItem = self.srcContainer and self.srcContainer:getContainingItem()
        if containingItem then
            markGridDirty(containingItem:getContainer(), playerNum)
        end
    end

    print(TAG .. " installed=true fix=refresh-grids-after-transfer")
end)
