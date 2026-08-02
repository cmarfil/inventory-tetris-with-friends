require("ISUI/ISInventoryPaneContextMenu")
local ItemContainerGrid = require("InventoryTetris/Model/ItemContainerGrid")
local ItemGridUI = require("InventoryTetris/UI/Grid/ItemGridUI")

-- Fixes some quirks with the right click grab options
---@diagnostic disable: duplicate-set-field

-- MP FIX (grab-all partial transfers / stuck item overlays)
--
-- The previous implementation had three defects that together produced the
-- "some items move off the corpse, some don't, and the ones that don't keep
-- rendering an overlay" bug:
--
--   1. It bailed out of the whole batch with `return` the moment one item had
--      no fitting container, so every remaining item was silently dropped.
--   2. It queued its own ISInventoryTransferAction per item AND then called the
--      vanilla handler, which queues a second transfer for the same item. In SP
--      the duplicate fails harmlessly; in MP the redundant action races the
--      server's authoritative move and leaves the client grid holding a stale
--      stack -- the stuck overlay.
--   3. It gated each transfer on `gridContainer:canAddItem(item)` evaluated
--      *before* any queued transfer had run, so the check answered for a world
--      state that no longer existed by the time the action executed.
--
-- The fix: queue exactly one transfer per item, never abort the batch, and let
-- each action re-validate at execution time. Actions run sequentially, so by
-- the time item N executes, items 1..N-1 have actually landed and the grid is
-- accurate. `enforceTetrisRules` makes the action place into the grid (or the
-- overflow area) rather than blindly appending.

Events.OnGameBoot.Add(function()
    -- Picks the best backpack for `item`, falling back to a real container so an
    -- item is never silently skipped.
    local function pickTargetContainer(item, targetContainers, playerNum, playerObj)
        for _, testContainer in ipairs(targetContainers) do
            local gridContainer = ItemContainerGrid.GetOrCreate(testContainer, playerNum)
            if gridContainer:canAddItem(item) then
                return testContainer
            end
        end

        -- Nothing reported free space. That answer is based on a pre-transfer
        -- snapshot of the grid and is often wrong mid-batch, so we still send the
        -- item to a real container and let the action decide at run time. Tetris
        -- routes anything that genuinely does not fit into the overflow area,
        -- which is recoverable; skipping the item is not.
        return targetContainers[1] or playerObj:getInventory()
    end

    local function quickMoveItems(items, playerNum)
        local playerObj = getSpecificPlayer(playerNum)
        if not playerObj then return false end

        local invPage = getPlayerInventory(playerNum)
        if not invPage then return false end

        local targetContainers = ItemGridUI.getOrderedBackpacks(invPage)

        local queuedAny = false
        for _, item in ipairs(items) do
            -- Items can go stale between menu build and click (another player
            -- looted the corpse first). Skip those individually, never abort.
            local sourceContainer = item and item:getContainer()

            if sourceContainer then
                local targetContainer = pickTargetContainer(item, targetContainers, playerNum, playerObj)

                if targetContainer and targetContainer ~= sourceContainer then
                    local transfer = ISInventoryTransferAction:new(playerObj, item, sourceContainer, targetContainer)
                    transfer.enforceTetrisRules = true

                    -- The queue re-checks isValid() at execution time; this call
                    -- only avoids queueing obviously dead entries.
                    local ok, valid = pcall(function() return transfer:isValid() end)
                    if ok and valid then
                        ISTimedActionQueue.add(transfer)
                        queuedAny = true
                    end
                end
            end
        end

        return queuedAny
    end

    -- NOTE: we deliberately do NOT chain to the original handlers. They queue a
    -- second, untargeted transfer for every item, which is the source of the MP
    -- desync. quickMoveItems fully replaces their behaviour.

    function ISInventoryPaneContextMenu.onGrabItems(stacks, playerNum)
        quickMoveItems(ISInventoryPane.getActualItems(stacks), playerNum)
    end

    function ISInventoryPaneContextMenu.onGrabHalfItems(stacks, playerNum)
        local allItems = ISInventoryPane.getActualItems(stacks)

        -- The old code did `halfItems[count] = nil` to make ipairs stop early,
        -- which also discarded the item at that index. Build the slice instead.
        local halfItems = {}
        for i = 1, math.ceil(#allItems / 2) do
            halfItems[i] = allItems[i]
        end

        quickMoveItems(halfItems, playerNum)
    end

    function ISInventoryPaneContextMenu.onGrabOneItems(stacks, playerNum)
        local items = ISInventoryPane.getActualItems(stacks)
        if items[1] then
            quickMoveItems({ items[1] }, playerNum)
        end
    end
end)
