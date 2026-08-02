local TetrisItemData = require("InventoryTetris/Data/TetrisItemData")
local TetrisItemCategory = require("InventoryTetris/Data/TetrisItemCategory")

-- Keeps track of a stack of items in the item grid, holding the id of each item in the stack as well as position and rotation
-- Purely static code as these need to be serialized into modData

---@class ItemStack
---@field public itemIDs table<number, boolean>
---@field public count number
---@field public x number
---@field public y number
---@field public isRotated boolean
---@field public itemType string
---@field public category string
---@field private _frontItem InventoryItem
---@field private _frontItemId number
local ItemStack = {}

---@return ItemStack
function ItemStack.create(x, y, isRotated, itemFullType, category)
    local stack = {}
    stack.itemIDs = {}
    stack.count = 0
    stack.x = x
    stack.y = y
    stack.isRotated = isRotated and true or false
    stack.itemType = itemFullType
    stack.category = category
    return stack
end

function ItemStack.copyWithoutItems(stack)
    return ItemStack.create(stack.x, stack.y, stack.isRotated, stack.itemType, stack.category)
end

function ItemStack.createTempStack(item)
    local stack = ItemStack.create(0, 0, false, item:getFullType(), TetrisItemCategory.getCategory(item))
    ItemStack.addItem(stack, item)
    return stack
end

---comment
---@param stack ItemStack
---@param inventory ItemContainer
---@return InventoryItem
function ItemStack.getFrontItem(stack, inventory)
    if stack._frontItem and stack._frontItem:getContainer() == inventory then
        return stack._frontItem
    end

    for itemID, _ in pairs(stack.itemIDs) do
        local item = inventory:getItemWithID(itemID)
        if item then
            stack._frontItem = item
            stack._frontItemId = itemID
            return item
        end
    end

    ---@diagnostic disable-next-line: return-type-mismatch
    return nil
end

function ItemStack.addItem(stack, item)
    if stack.itemIDs[item:getID()] then
        return -- Already in stack
    end
    stack.itemIDs[item:getID()] = true
    stack.count = stack.count + 1
end

function ItemStack.removeItem(stack, item)
    local itemId = item:getID()
    if not stack.itemIDs[item:getID()] then
        return -- Not in stack
    end
    stack.itemIDs[item:getID()] = nil
    stack.count = stack.count - 1

    if stack._frontItem and stack._frontItem:getID() == itemId then
        stack._frontItem = nil
        stack._frontItemId = nil
    end
end

function ItemStack.containsItem(stack, item)
    return stack.itemIDs[item:getID()] ~= nil
end

-- BUG FIX #1: Recipe plans (literature that teaches recipes) must not stack
-- learned with unlearned copies. Two otherwise identical plans differ only in
-- whether the player has read them; getFullType() is the same either way.
-- We block stacking of any Literature item that has teachable recipes so that
-- learned / unlearned copies stay in separate grid cells.
local function _isRecipeTeachingLiterature(item)
    if not instanceof(item, "Literature") then
        return false
    end
    
    local ok, recipes = pcall(function()
        if item.getLearnedRecipes then
            return item:getLearnedRecipes()
        elseif item.getTeachedRecipes then
            return item:getTeachedRecipes()
        end
    end)
    if ok and recipes and recipes:size() > 0 then
        return true
    end

    return false
end

function ItemStack.canAddItem(stack, item)
    if stack.count == 0 then return true end

    if not ItemStack.isSameType(stack, item) then return false end

    -- BUG FIX #1: Prevent recipe-teaching literature from stacking so
    -- learned and unlearned plans remain in separate cells.
    if _isRecipeTeachingLiterature(item) then
        return false
    end

    if stack.count >= TetrisItemData.getMaxStackSize(item) then return false end

    return true
end

function ItemStack.isSameType(stack, item)
    return stack.itemType == item:getFullType()
end

function ItemStack.getAllItems(stack, inventory)
    local items = {}

    for itemID, _ in pairs(stack.itemIDs) do
        local item = inventory:getItemWithID(itemID)
        if item then table.insert(items, item) end
    end

    return items
end

---@param stack ItemStack
---@param inventory ItemContainer
---@param inventoryPane ISInventoryPane
function ItemStack.convertStackToVanillaStackList(stack, inventory, inventoryPane)
    return ItemStack.convertStacksToVanillaStackList({stack}, inventory, inventoryPane)
end

---@param stacks ItemStack[]
---@param inventory ItemContainer
---@param inventoryPane ISInventoryPane
function ItemStack.convertStacksToVanillaStackList(stacks, inventory, inventoryPane)
    if #stacks == 0 then return {} end
    local vanillaStacks = {}
    for _, stack in ipairs(stacks) do
        local items = ItemStack.getAllItems(stack, inventory)
        local vanillaStack = ItemStack._createVanillaStackFromItems(items, inventoryPane)
        vanillaStack.isRotated = stack.isRotated
        table.insert(vanillaStacks, vanillaStack)
    end
    return vanillaStacks
end

function ItemStack.createVanillaStackListFromItem(item, inventoryPane)
    return {ItemStack._createVanillaStackFromItems({item}, inventoryPane)}
end

-- Assumes all items are the same type
function ItemStack.createVanillaStackListFromItems(items, inventoryPane)
    return {ItemStack._createVanillaStackFromItems(items, inventoryPane)}
end

-- Assumes all items are the same type
function ItemStack._createVanillaStackFromItems(items, inventoryPane)
    local vanillaStack = {}
    vanillaStack.items = {}
    vanillaStack.invPanel = inventoryPane

    if items[1] then
        vanillaStack.name = items[1]:getName()
        vanillaStack.cat = items[1]:getDisplayCategory() or items[1]:getCategory();
    end

    local weight = 0

    -- Vanilla stacks keep a duplicate of the front item at index 1; every
    -- consumer that walks the list starts at 2 because of it.
    -- MP FIX: guard the empty case. Without this an empty `items` list produced
    -- a stack whose items[1] was nil, which downstream `frontItem` checks read
    -- as "no items" while #items still reported 1 -- an inconsistent stack that
    -- upsets the transfer paths.
    if items[1] then
        table.insert(vanillaStack.items, items[1])
        for _, item in ipairs(items) do
            table.insert(vanillaStack.items, item)
            weight = weight + item:getUnequippedWeight()
        end
    end

    vanillaStack.weight = weight
    vanillaStack.count = #vanillaStack.items -- Vanilla stacks count as 1 over their actual count

    return vanillaStack
end

return ItemStack
