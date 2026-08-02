-- Inventory Tetris dragged-icon rotation diagnostic.
--
-- Default: OFF.
--
-- When DEBUG_DRAG_ROTATION is false, this file exits immediately.
-- It installs no wrappers, no hooks, no events, does not require Inventory Tetris files,
-- and does not touch normal gameplay behavior.
--
-- To use:
-- 1. Set DEBUG_DRAG_ROTATION = true.
-- 2. Fully restart the game.
-- 3. Pick up an item that should visibly rotate.
-- 4. Reproduce the bug where the colored drop area rotates but the held icon does not.
-- 5. Send console lines tagged: [INVENTORY_TETRISP][DRAG_ROT_DEBUG]
-- 6. Set DEBUG_DRAG_ROTATION back to false after testing.

local DEBUG_DRAG_ROTATION = false

if not DEBUG_DRAG_ROTATION then
    return
end

local DEBUG_TAG = "[INVENTORY_TETRISP][DRAG_ROT_DEBUG]"
local DEBUG_EVERY_N_FRAMES = 20

local TetrisItemData = require("InventoryTetris/Data/TetrisItemData")
local DragAndDrop = require("InventoryTetris/System/DragAndDrop")
local DragItemRenderer = require("InventoryTetris/UI/TetrisDragItemRenderer")
local ItemGridUI = require("InventoryTetris/UI/Grid/ItemGridUI")

if DragItemRenderer.__InventoryTetrisDragRotationDebugInstalled then
    print(DEBUG_TAG .. " already-installed=true")
    return
end

DragItemRenderer.__InventoryTetrisDragRotationDebugInstalled = true

local originalRender = DragItemRenderer.render
local originalBulkRenderGridStacks = ItemGridUI._bulkRenderGridStacks

local DebugState = {
    inDragRenderer = false,
    renderer = nil,
    frame = 0,
    lastKey = nil,
    lastItemId = nil,
    lastRotated = nil,
    lastRenderData = nil,
}

local function text(value)
    if value == nil then
        return "nil"
    end
    return tostring(value)
end

local function boolText(value)
    return value == true and "true" or "false"
end

local function safeCall(defaultValue, callback)
    local ok, result = pcall(callback)
    if ok then
        return result
    end
    return defaultValue
end

local function safeGetFullType(item)
    if not item or not item.getFullType then
        return "nil"
    end

    return text(safeCall("ERR", function()
        return item:getFullType()
    end))
end

local function safeGetId(item)
    if not item or not item.getID then
        return "nil"
    end

    return text(safeCall("ERR", function()
        return item:getID()
    end))
end

local function safeGetItemSize(item, isRotated)
    if not item then
        return nil, nil
    end

    local ok, w, h = pcall(function()
        return TetrisItemData.getItemSize(item, isRotated)
    end)

    if ok then
        return w, h
    end

    return "ERR", "ERR"
end

local function safeIsVisible(element)
    if not element or not element.isVisible then
        return true
    end

    return safeCall(true, function()
        return element:isVisible() ~= false
    end)
end

local function safeIsMouseOver(element)
    if not element or not element.isMouseOver then
        return false
    end

    return safeCall(false, function()
        return element:isMouseOver() == true
    end)
end

local function safeGetElementBounds(element)
    if not element then
        return false, nil, nil, nil, nil
    end

    if not element.getAbsoluteX or not element.getAbsoluteY or not element.getWidth or not element.getHeight then
        return false, nil, nil, nil, nil
    end

    local ok, x, y, w, h = pcall(function()
        return element:getAbsoluteX(), element:getAbsoluteY(), element:getWidth(), element:getHeight()
    end)

    if ok and x and y and w and h then
        return true, x, y, w, h
    end

    return false, nil, nil, nil, nil
end

local function isMouseActuallyInsideElement(element)
    if not element then
        return false
    end

    if not safeIsVisible(element) then
        return false
    end

    local ok, x, y, w, h = safeGetElementBounds(element)
    if not ok then
        return false
    end

    local mx = getMouseX()
    local my = getMouseY()

    return mx >= x and mx <= x + w and my >= y and my <= y + h
end

local function safeStackRotation(stack)
    if type(stack) ~= "table" then
        return "non-table"
    end

    if stack.isRotated == true then
        return "true"
    end

    if stack.isRotated == false then
        return "false"
    end

    return "nil"
end

local function safeStackCount(stack)
    if type(stack) ~= "table" then
        return "non-table"
    end

    if type(stack.items) == "table" then
        return tostring(#stack.items)
    end

    if stack.items and stack.items.size then
        return text(safeCall("ERR", function()
            return stack.items:size()
        end))
    end

    if stack.count ~= nil then
        return text(stack.count)
    end

    return "unknown"
end

local function describeMouseDragShape()
    if not ISMouseDrag then
        return "no-ISMouseDrag"
    end

    local dragging = ISMouseDrag.dragging
    if not dragging then
        return "nil"
    end

    if type(dragging) ~= "table" then
        return type(dragging)
    end

    if dragging.items then
        return "single-stack"
    end

    if dragging[1] then
        return "stack-list"
    end

    return "table-unknown"
end

local function buildRenderData(renderer)
    local item = DragAndDrop.getDraggedItem()
    if not item then
        return nil
    end

    local dragRotated = DragAndDrop.isDraggedItemRotated() == true

    local normalW, normalH = safeGetItemSize(item, false)
    local rotatedW, rotatedH = safeGetItemSize(item, true)
    local expectedW, expectedH = safeGetItemSize(item, dragRotated)

    local panel = renderer and renderer.equipmentUiPanel or nil
    local boundsOk, panelX, panelY, panelW, panelH = safeGetElementBounds(panel)

    if not boundsOk then
        panelX, panelY, panelW, panelH = "nil", "nil", "nil", "nil"
    end

    local vanillaStack = DragAndDrop.getDraggedStack()

    return {
        renderer = renderer,
        panel = panel,

        item = item,
        itemType = safeGetFullType(item),
        itemId = safeGetId(item),

        previewRotated = dragRotated,
        mouseDragRaw = ISMouseDrag and ISMouseDrag.rotateDrag or nil,

        normalW = normalW,
        normalH = normalH,
        rotatedW = rotatedW,
        rotatedH = rotatedH,
        expectedW = expectedW,
        expectedH = expectedH,

        equipmentMouseOver = safeIsMouseOver(panel),
        equipmentActualInside = isMouseActuallyInsideElement(panel),
        equipmentVisible = safeIsVisible(panel),

        panelX = panelX,
        panelY = panelY,
        panelW = panelW,
        panelH = panelH,

        mouseAbsX = getMouseX(),
        mouseAbsY = getMouseY(),
        mouseLocalX = renderer and renderer.getMouseX and renderer:getMouseX() or "nil",
        mouseLocalY = renderer and renderer.getMouseY and renderer:getMouseY() or "nil",

        mouseDragShape = describeMouseDragShape(),
        vanillaStackRotated = safeStackRotation(vanillaStack),
        vanillaStackCount = safeStackCount(vanillaStack),
    }
end

local function isLargeEnoughToShowRotation(w, h)
    local nw = tonumber(w)
    local nh = tonumber(h)

    if not nw or not nh then
        return false
    end

    return nw > 1 or nh > 1
end

local function shouldPrint(reason, data)
    DebugState.frame = DebugState.frame + 1

    local key = table.concat({
        text(reason),
        text(data.itemId),
        boolText(data.previewRotated),
        text(data.expectedW) .. "x" .. text(data.expectedH),
        text(data.actualIconW) .. "x" .. text(data.actualIconH),
        boolText(data.actualIconRotated),
        text(data.iconStackRotated),
        boolText(data.equipmentMouseOver),
        boolText(data.equipmentActualInside),
        text(data.mouseDragShape),
    }, "|")

    if reason ~= "state" then
        DebugState.lastKey = key
        return true
    end

    if key ~= DebugState.lastKey then
        DebugState.lastKey = key
        return true
    end

    return DebugState.frame % DEBUG_EVERY_N_FRAMES == 0
end

local function printData(reason, data)
    if not shouldPrint(reason, data) then
        return
    end

    print(
        DEBUG_TAG
        .. " reason=" .. text(reason)
        .. " item=" .. text(data.itemType)
        .. " id=" .. text(data.itemId)

        .. " previewRotated=" .. boolText(data.previewRotated)
        .. " mouseDragRaw=" .. text(data.mouseDragRaw)

        .. " normalSize=" .. text(data.normalW) .. "x" .. text(data.normalH)
        .. " rotatedSize=" .. text(data.rotatedW) .. "x" .. text(data.rotatedH)
        .. " expectedIconSize=" .. text(data.expectedW) .. "x" .. text(data.expectedH)

        .. " actualIconSize=" .. text(data.actualIconW) .. "x" .. text(data.actualIconH)
        .. " actualIconRotated=" .. boolText(data.actualIconRotated)

        .. " iconStackRotated=" .. text(data.iconStackRotated)
        .. " iconStackCount=" .. text(data.iconStackCount)

        .. " equipmentMouseOver=" .. boolText(data.equipmentMouseOver)
        .. " equipmentActualInside=" .. boolText(data.equipmentActualInside)
        .. " equipmentVisible=" .. boolText(data.equipmentVisible)
        .. " equipmentBounds=" .. text(data.panelX) .. "," .. text(data.panelY) .. "," .. text(data.panelW) .. "," .. text(data.panelH)

        .. " mouseAbs=" .. text(data.mouseAbsX) .. "," .. text(data.mouseAbsY)
        .. " mouseLocal=" .. text(data.mouseLocalX) .. "," .. text(data.mouseLocalY)

        .. " mouseDragShape=" .. text(data.mouseDragShape)
        .. " vanillaStackRotated=" .. text(data.vanillaStackRotated)
        .. " vanillaStackCount=" .. text(data.vanillaStackCount)
    )
end

local function mergeBulkInstructionData(data, instructions)
    if type(instructions) ~= "table" then
        data.actualIconW = "no-instructions"
        data.actualIconH = "no-instructions"
        data.actualIconRotated = false
        data.iconStackRotated = "no-instructions"
        data.iconStackCount = "no-instructions"
        return data
    end

    local instruction = instructions[1]
    if type(instruction) ~= "table" then
        data.actualIconW = "no-instruction-1"
        data.actualIconH = "no-instruction-1"
        data.actualIconRotated = false
        data.iconStackRotated = "no-instruction-1"
        data.iconStackCount = "no-instruction-1"
        return data
    end

    local iconStack = instruction[1]

    -- Current DragItemRenderer sends:
    -- { stack, item, xPos, yPos, itemW, itemH, 1, isRotated, false, true }
    data.actualIconW = instruction[5]
    data.actualIconH = instruction[6]
    data.actualIconRotated = instruction[8] == true
    data.iconStackRotated = safeStackRotation(iconStack)
    data.iconStackCount = safeStackCount(iconStack)

    return data
end

function DragItemRenderer:render()
    DebugState.inDragRenderer = true
    DebugState.renderer = self
    DebugState.lastRenderData = buildRenderData(self)

    local ok, err = pcall(function()
        originalRender(self)
    end)

    DebugState.inDragRenderer = false
    DebugState.renderer = nil
    DebugState.lastRenderData = nil

    if not ok then
        error(tostring(err))
    end
end

function ItemGridUI._bulkRenderGridStacks(ui, instructions, alpha, playerObj)
    if DebugState.inDragRenderer and DebugState.lastRenderData then
        local data = DebugState.lastRenderData
        mergeBulkInstructionData(data, instructions)

        local reason = "state"

        local expectedLarge = isLargeEnoughToShowRotation(data.expectedW, data.expectedH)
        local actualTiny = data.actualIconW == 1 and data.actualIconH == 1

        if DebugState.lastItemId ~= nil and DebugState.lastItemId ~= data.itemId then
            reason = "item-changed"
        elseif DebugState.lastRotated ~= nil and DebugState.lastRotated ~= data.previewRotated then
            reason = "rotation-changed"
        elseif data.actualIconRotated ~= data.previewRotated then
            reason = "rotation-mismatch-preview-vs-icon"
        elseif data.iconStackRotated ~= "non-table"
            and data.iconStackRotated ~= "nil"
            and data.iconStackRotated ~= boolText(data.previewRotated) then
            reason = "rotation-mismatch-stack-vs-preview"
        elseif expectedLarge and actualTiny and not data.equipmentActualInside then
            reason = "bad-tiny-away-from-equipment"
        elseif data.actualIconW ~= data.expectedW or data.actualIconH ~= data.expectedH then
            reason = "icon-size-differs-from-expected"
        end

        DebugState.lastItemId = data.itemId
        DebugState.lastRotated = data.previewRotated

        printData(reason, data)
    end

    return originalBulkRenderGridStacks(ui, instructions, alpha, playerObj)
end

print(DEBUG_TAG .. " installed=true")