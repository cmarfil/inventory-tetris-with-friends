-- Inventory Tetris / Overflow placement debug v2
-- Default: OFF. Set DEBUG_OVERFLOW_PLACEMENT = true, restart the game, reproduce the issue, then send console.txt.

local DEBUG_OVERFLOW_PLACEMENT = false

-- Hard-disabled means this file installs no hooks, registers no events,
-- and requires no Inventory Tetris files unless DEBUG_OVERFLOW_PLACEMENT is true.
if not DEBUG_OVERFLOW_PLACEMENT then
    return
end

-- Optional filters. Leave nil/false to trace every overflow/unpositioned item.
local TARGET_FULL_TYPE = nil              -- Example: "Moveables.Moveable.WhiteBath"
local TARGET_DISPLAY_CONTAINS = nil       -- Example: "White Bath"
local TRACE_TRANSFER_ACTIONS = true
local TRACE_INSERT_ATTEMPTS = true
local TRACE_OVERFLOW_RENDERER = true
local TRACE_UNPOSITIONED_QUEUE = true
local TRACE_EVERY_N_TICKS = 60            -- raise if the log is too noisy

local PREFIX = "[INVENTORY_TETRIS] [OverflowPlacementDebug]"
local installed = false
local tickCounter = 0
local recent = {}

local function safe(fn, fallback)
    local ok, result = pcall(fn)
    if ok then return result end
    return fallback
end

local function safeSize(TetrisItemData, item, rotated)
    if not TetrisItemData or not TetrisItemData.getItemSize or not item then return nil, nil end

    -- Kahlua pcall can lose extra return values, so capture them inside a table.
    local ok, values = pcall(function()
        local w, h = TetrisItemData.getItemSize(item, rotated)
        return { w, h }
    end)

    if ok and values then
        return values[1], values[2]
    end

    return nil, nil
end

local function safeUnsquishedSize(TetrisItemData, item)
    if not TetrisItemData or not TetrisItemData.getItemSizeUnsquished or not item then return nil, nil end

    local ok, values = pcall(function()
        local w, h = TetrisItemData.getItemSizeUnsquished(item)
        return { w, h }
    end)

    if ok and values then
        return values[1], values[2]
    end

    return nil, nil
end

local function say(...)
    local msg = PREFIX
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function method0(obj, name, fallback)
    if not obj then return fallback end
    local fn = obj[name]
    if not fn then return fallback end
    return safe(function() return fn(obj) end, fallback)
end

local function lowerContains(text, needle)
    if not text or not needle then return false end
    text = string.lower(tostring(text))
    needle = string.lower(tostring(needle))
    return string.find(text, needle, 1, true) ~= nil
end

local function itemId(item)
    if not item then return "nil" end
    return tostring(method0(item, "getID", tostring(item)))
end

local function containerText(container)
    if not container then return "container=nil" end
    local typ = method0(container, "getType", "?")
    local containing = method0(container, "getContainingItem", nil)
    if containing then
        return "container=" .. tostring(typ)
            .. " containing=" .. tostring(method0(containing, "getFullType", "?"))
            .. "/" .. tostring(method0(containing, "getDisplayName", "?"))
    end
    local parent = method0(container, "getParent", nil)
    return "container=" .. tostring(typ) .. " parent=" .. tostring(parent)
end

local function itemText(item)
    if not item then return "item=nil" end
    local container = method0(item, "getContainer", nil)
    return "item=" .. tostring(method0(item, "getFullType", tostring(item)))
        .. " id=" .. itemId(item)
        .. " display=" .. tostring(method0(item, "getDisplayName", method0(item, "getName", "?")))
        .. " cat=" .. tostring(method0(item, "getCategory", "?"))
        .. " weight=" .. tostring(method0(item, "getActualWeight", method0(item, "getWeight", "?")))
        .. " favorite=" .. tostring(method0(item, "isFavorite", nil))
        .. " equipped=" .. tostring(method0(item, "isEquipped", nil))
        .. " attachedSlot=" .. tostring(method0(item, "getAttachedSlot", nil))
        .. " " .. containerText(container)
end

local function isTargetItem(item)
    if not item then return false end
    local fType = method0(item, "getFullType", nil)
    local display = method0(item, "getDisplayName", method0(item, "getName", nil))

    if TARGET_FULL_TYPE and fType ~= TARGET_FULL_TYPE then
        return false
    end
    if TARGET_DISPLAY_CONTAINS and not lowerContains(display, TARGET_DISPLAY_CONTAINS) and not lowerContains(fType, TARGET_DISPLAY_CONTAINS) then
        return false
    end
    return true
end

local function once(key, ...)
    local now = getTimestampMs and getTimestampMs() or 0
    local last = recent[key]
    if last and now - last < 1000 then return end
    recent[key] = now
    say(...)
end

local function textureText(item)
    local tex = item and (method0(item, "getTex", nil) or method0(item, "getTexture", nil)) or nil
    if not tex then return "texture=nil" end
    return "texture w=" .. tostring(method0(tex, "getWidth", "?"))
        .. " h=" .. tostring(method0(tex, "getHeight", "?"))
        .. " orig=" .. tostring(method0(tex, "getWidthOrig", "?")) .. "x" .. tostring(method0(tex, "getHeightOrig", "?"))
        .. " offset=" .. tostring(method0(tex, "getOffsetX", "?")) .. "," .. tostring(method0(tex, "getOffsetY", "?"))
end

local function gridText(grid)
    if not grid then return "grid=nil" end
    return "gridIndex=" .. tostring(grid.gridIndex)
        .. " key=" .. tostring(grid.gridKey)
        .. " size=" .. tostring(grid.width) .. "x" .. tostring(grid.height)
        .. " floor=" .. tostring(grid.isFloor)
        .. " prox=" .. tostring(grid.isProxInv)
        .. " corpse=" .. tostring(grid.isCorpse)
        .. " stackCount=" .. tostring(grid.persistentData and grid.persistentData.stacks and #grid.persistentData.stacks or nil)
end

local function getItemSizeText(TetrisItemData, item)
    if not TetrisItemData or not item then return "size=?" end
    local w, h = safeSize(TetrisItemData, item, false)
    local rw, rh = safeSize(TetrisItemData, item, true)
    local uw, uh = safeUnsquishedSize(TetrisItemData, item)

    local text = "size=" .. tostring(w) .. "x" .. tostring(h)
        .. " rotated=" .. tostring(rw) .. "x" .. tostring(rh)
    if uw then
        text = text .. " unsquished=" .. tostring(uw) .. "x" .. tostring(uh)
    end
    return text
end

local function countFreeCells(grid)
    if not grid or not grid.stackMap then return "freeCells=?" end
    local free = 0
    local total = 0
    for x = 0, (grid.width or 0) - 1 do
        for y = 0, (grid.height or 0) - 1 do
            total = total + 1
            if not (grid.stackMap[x] and grid.stackMap[x][y]) then
                free = free + 1
            end
        end
    end
    return "freeCells=" .. tostring(free) .. "/" .. tostring(total)
end

local function findFirstBlocker(grid, xPos, yPos, w, h)
    if not grid then return "no grid" end
    if not grid._isInBounds or not safe(function() return grid:_isInBounds(xPos, yPos) end, false) then
        return "top-left out of bounds at " .. tostring(xPos) .. "," .. tostring(yPos)
    end
    if not safe(function() return grid:_isInBounds(xPos + w - 1, yPos + h - 1) end, false) then
        return "bottom-right out of bounds at " .. tostring(xPos + w - 1) .. "," .. tostring(yPos + h - 1)
    end

    for x = xPos, xPos + w - 1 do
        for y = yPos, yPos + h - 1 do
            local stack = grid.stackMap and grid.stackMap[x] and grid.stackMap[x][y]
            if stack then
                return "blocked at " .. tostring(x) .. "," .. tostring(y)
                    .. " by stackType=" .. tostring(stack.itemType)
                    .. " stack=" .. tostring(stack)
            end
        end
    end
    return "area appears free"
end

local function diagnoseGrid(TetrisItemData, TetrisValidation, ItemStack, grid, item, rotated)
    if not grid then return "grid=nil" end
    if not item then return "item=nil" end

    local w, h = safeSize(TetrisItemData, item, rotated)
    if not w or not h then return "cannot read item size" end

    local validation = "validation=skipped"
    if TetrisValidation and TetrisValidation.validateInsert and not grid.isProxInv then
        local ok = safe(function() return TetrisValidation.validateInsert(grid.inventory, grid.containerDefinition, item) end, "ERR")
        validation = "validation=" .. tostring(ok)
        if ok == false then
            return validation .. " " .. gridText(grid) .. " " .. countFreeCells(grid)
        end
    end

    local canStack = false
    if ItemStack and ItemStack.canAddItem and grid.persistentData and grid.persistentData.stacks then
        for _, stack in ipairs(grid.persistentData.stacks) do
            if safe(function() return ItemStack.canAddItem(stack, item) end, false) then
                canStack = true
                break
            end
        end
    end

    if canStack then
        return validation .. " canStack=true " .. gridText(grid)
    end

    if w > (grid.width or 0) or h > (grid.height or 0) then
        return validation .. " tooLargeForGrid=true item=" .. tostring(w) .. "x" .. tostring(h)
            .. " " .. gridText(grid) .. " " .. countFreeCells(grid)
    end

    local hasFree = grid.hasFreeSlot and safe(function() return grid:hasFreeSlot() end, nil)
    if hasFree == false then
        return validation .. " noFreeSingleCells=true " .. gridText(grid) .. " " .. countFreeCells(grid)
    end

    for x = 0, (grid.width or 0) - w do
        for y = 0, (grid.height or 0) - h do
            local free = safe(function() return grid:_isAreaFree(x, y, w, h) end, false)
            if free then
                return validation .. " fitsAt=" .. tostring(x) .. "," .. tostring(y)
                    .. " rotated=" .. tostring(rotated) .. " " .. gridText(grid)
            end
        end
    end

    return validation .. " noContiguousArea=true item=" .. tostring(w) .. "x" .. tostring(h)
        .. " rotated=" .. tostring(rotated)
        .. " firstCellReason=" .. findFirstBlocker(grid, 0, 0, w, h)
        .. " " .. gridText(grid) .. " " .. countFreeCells(grid)
end

local function diagnoseContainerGrid(label, ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, containerGrid, item)
    if not isTargetItem(item) then return end
    if not containerGrid then
        say(label, "containerGrid=nil", itemText(item))
        return
    end

    local allowed = "allowed=?"
    if containerGrid.isItemAllowed then
        allowed = "allowed=" .. tostring(safe(function() return containerGrid:isItemAllowed(item) end, "ERR"))
    end

    say(label, itemText(item), getItemSizeText(TetrisItemData, item), textureText(item), allowed,
        "primaryGrids=" .. tostring(containerGrid.grids and #containerGrid.grids or nil),
        "overflowCount=" .. tostring(containerGrid.overflow and #containerGrid.overflow or nil))

    if containerGrid.grids then
        for idx, grid in ipairs(containerGrid.grids) do
            say(label .. " primary[" .. tostring(idx) .. "]", diagnoseGrid(TetrisItemData, TetrisValidation, ItemStack, grid, item, false))
            say(label .. " primary[" .. tostring(idx) .. "]", diagnoseGrid(TetrisItemData, TetrisValidation, ItemStack, grid, item, true))
        end
    end

    if containerGrid.secondaryGrids then
        for secondary, grids in pairs(containerGrid.secondaryGrids) do
            for idx, grid in ipairs(grids) do
                say(label .. " secondary[" .. tostring(secondary) .. ":" .. tostring(idx) .. "]", diagnoseGrid(TetrisItemData, TetrisValidation, ItemStack, grid, item, false))
                say(label .. " secondary[" .. tostring(secondary) .. ":" .. tostring(idx) .. "]", diagnoseGrid(TetrisItemData, TetrisValidation, ItemStack, grid, item, true))
            end
        end
    end
end

local function install()
    if installed then return end
    installed = true

    local TetrisItemData = require("InventoryTetris/Data/TetrisItemData")
    local TetrisValidation = require("InventoryTetris/Data/TetrisValidation")
    local ItemStack = require("InventoryTetris/Model/ItemStack")
    local ItemContainerGrid = require("InventoryTetris/Model/ItemContainerGrid")
    local GridOverflowRenderer = nil
    pcall(function() GridOverflowRenderer = require("InventoryTetris/UI/Container/GridOverflowRenderer") end)
    if not GridOverflowRenderer then
        pcall(function() GridOverflowRenderer = require("InventoryTetris/UI/GridOverflowRenderer") end)
    end
    if not GridOverflowRenderer then
        pcall(function() GridOverflowRenderer = require("InventoryTetris/UI/Grid/GridOverflowRenderer") end)
    end

    local GridAutoDropSystem = nil
    pcall(function() GridAutoDropSystem = require("InventoryTetris/System/GridAutoDropSystem") end)
    if not GridAutoDropSystem then
        pcall(function() GridAutoDropSystem = require("InventoryTetris/GridAutoDropSystem") end)
    end

    pcall(require, "TimedActions/ISInventoryTransferAction")

    say("installing", "TARGET_FULL_TYPE=" .. tostring(TARGET_FULL_TYPE), "TARGET_DISPLAY_CONTAINS=" .. tostring(TARGET_DISPLAY_CONTAINS))
    say("module status", "GridOverflowRenderer=" .. tostring(GridOverflowRenderer ~= nil), "GridAutoDropSystem=" .. tostring(GridAutoDropSystem ~= nil))

    if TRACE_INSERT_ATTEMPTS and ItemContainerGrid then
        if ItemContainerGrid.attemptToInsertItem and not ItemContainerGrid.OverflowPlacementDebugWrapped_attemptToInsertItem then
            local oldAttempt = ItemContainerGrid.attemptToInsertItem
            function ItemContainerGrid:attemptToInsertItem(item, preferRotated, isDisorganized, ...)
                local result = oldAttempt(self, item, preferRotated, isDisorganized, ...)
                if isTargetItem(item) and not result then
                    diagnoseContainerGrid("attemptToInsertItem FAILED preferRotated=" .. tostring(preferRotated) .. " disorganized=" .. tostring(isDisorganized), ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, self, item)
                end
                return result
            end
            ItemContainerGrid.OverflowPlacementDebugWrapped_attemptToInsertItem = true
        end

        if ItemContainerGrid.insertItem and not ItemContainerGrid.OverflowPlacementDebugWrapped_insertItem then
            local oldInsert = ItemContainerGrid.insertItem
            function ItemContainerGrid:insertItem(item, gridX, gridY, gridIndex, isRotated, secondaryTarget, ...)
                local result = oldInsert(self, item, gridX, gridY, gridIndex, isRotated, secondaryTarget, ...)
                if isTargetItem(item) and not result then
                    diagnoseContainerGrid("insertItem FAILED target=" .. tostring(gridX) .. "," .. tostring(gridY) .. " gridIndex=" .. tostring(gridIndex) .. " rotated=" .. tostring(isRotated) .. " secondary=" .. tostring(secondaryTarget), ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, self, item)
                end
                return result
            end
            ItemContainerGrid.OverflowPlacementDebugWrapped_insertItem = true
        end

        if ItemContainerGrid.autoPositionItem and not ItemContainerGrid.OverflowPlacementDebugWrapped_autoPositionItem then
            local oldAuto = ItemContainerGrid.autoPositionItem
            function ItemContainerGrid:autoPositionItem(item, isDisorganized, ...)
                local result = oldAuto(self, item, isDisorganized, ...)
                if isTargetItem(item) and not result then
                    diagnoseContainerGrid("autoPositionItem FAILED disorganized=" .. tostring(isDisorganized), ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, self, item)
                end
                return result
            end
            ItemContainerGrid.OverflowPlacementDebugWrapped_autoPositionItem = true
        end
    end

    if GridAutoDropSystem and not GridAutoDropSystem.OverflowPlacementDebugWrapped_processItems then
        local oldProcessItems = GridAutoDropSystem._processItems
        if type(oldProcessItems) == "function" then
            function GridAutoDropSystem._processItems(playerNum, items, ...)
                if items then
                    for _, item in ipairs(items) do
                        if isTargetItem(item) then
                            say("GridAutoDropSystem._processItems ENTER", "player=" .. tostring(playerNum), itemText(item))
                        end
                    end
                end

                local result = oldProcessItems(playerNum, items, ...)

                if items then
                    for _, item in ipairs(items) do
                        if isTargetItem(item) then
                            local container = method0(item, "getContainer", nil)
                            local grid = container and ItemContainerGrid.FindInstance and ItemContainerGrid.FindInstance(container, playerNum) or nil
                            diagnoseContainerGrid("GridAutoDropSystem._processItems EXIT player=" .. tostring(playerNum), ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, grid, item)
                        end
                    end
                end

                return result
            end
            GridAutoDropSystem.OverflowPlacementDebugWrapped_processItems = true
        end

        local oldHandleDropItem = GridAutoDropSystem._handleDropItem
        if type(oldHandleDropItem) == "function" and not GridAutoDropSystem.OverflowPlacementDebugWrapped_handleDropItem then
            function GridAutoDropSystem._handleDropItem(item, playerNum, ...)
                if isTargetItem(item) then
                    say("GridAutoDropSystem._handleDropItem ENTER", "player=" .. tostring(playerNum), itemText(item))
                end
                local result = oldHandleDropItem(item, playerNum, ...)
                if isTargetItem(item) then
                    say("GridAutoDropSystem._handleDropItem EXIT", "player=" .. tostring(playerNum), itemText(item))
                end
                return result
            end
            GridAutoDropSystem.OverflowPlacementDebugWrapped_handleDropItem = true
        end
    end

    if TRACE_TRANSFER_ACTIONS and ISInventoryTransferAction and ISInventoryTransferAction.transferItem and not ISInventoryTransferAction.OverflowPlacementDebugWrapped_transferItem then
        local oldTransferItem = ISInventoryTransferAction.transferItem
        function ISInventoryTransferAction:transferItem(item, ...)
            local target = item or self.item
            if isTargetItem(target) then
                say("transferItem ENTER", itemText(target), "src={" .. containerText(self.srcContainer) .. "}", "dest={" .. containerText(self.destContainer) .. "}",
                    "gridX=" .. tostring(self.gridX), "gridY=" .. tostring(self.gridY), "gridIndex=" .. tostring(self.gridIndex), "rotated=" .. tostring(self.isRotated), "enforce=" .. tostring(self.enforceTetrisRules))
            end
            local result = oldTransferItem(self, item, ...)
            if isTargetItem(target) then
                local destGrid = nil
                if target and self.destContainer and ItemContainerGrid and ItemContainerGrid.FindInstance then
                    destGrid = ItemContainerGrid.FindInstance(self.destContainer, self.character and self.character:getPlayerNum() or 0)
                end
                diagnoseContainerGrid("transferItem EXIT", ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, destGrid, target)
            end
            return result
        end
        ISInventoryTransferAction.OverflowPlacementDebugWrapped_transferItem = true
    end

    if TRACE_OVERFLOW_RENDERER and GridOverflowRenderer and GridOverflowRenderer.render and not GridOverflowRenderer.OverflowPlacementDebugWrapped_render then
        local oldRender = GridOverflowRenderer.render
        function GridOverflowRenderer:render(...)
            local overflow = self.containerGrid and self.containerGrid.overflow
            if overflow and #overflow > 0 then
                for idx, stack in ipairs(overflow) do
                    local item = ItemStack.getFrontItem(stack, self.inventory)
                    if isTargetItem(item) then
                        local key = "overflow:" .. itemId(item) .. ":" .. tostring(idx)
                        once(key, "overflow renderer", "index=" .. tostring(idx), "stackType=" .. tostring(stack and stack.itemType), itemText(item))
                        diagnoseContainerGrid("overflow renderer diagnosis", ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, self.containerGrid, item)
                    end
                end
            end
            return oldRender(self, ...)
        end
        GridOverflowRenderer.OverflowPlacementDebugWrapped_render = true
    end

    if TRACE_UNPOSITIONED_QUEUE and Events and Events.OnTick then
        Events.OnTick.Add(function()
            tickCounter = tickCounter + 1
            if TRACE_EVERY_N_TICKS > 1 and tickCounter % TRACE_EVERY_N_TICKS ~= 0 then return end
            if not ItemContainerGrid._unpositionedItemSetsByPlayer then return end

            for playerNum, itemSet in pairs(ItemContainerGrid._unpositionedItemSetsByPlayer) do
                for item, _ in pairs(itemSet) do
                    if isTargetItem(item) then
                        local container = method0(item, "getContainer", nil)
                        local grid = container and ItemContainerGrid.FindInstance and ItemContainerGrid.FindInstance(container, playerNum) or nil
                        diagnoseContainerGrid("unpositioned queue player=" .. tostring(playerNum), ItemContainerGrid, TetrisItemData, TetrisValidation, ItemStack, grid, item)
                    end
                end
            end
        end)
    end

    say("installed")
end

Events.OnGameStart.Add(install)
