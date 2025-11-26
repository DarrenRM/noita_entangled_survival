-- ============================================================================
-- SURVIVAL MODE - INVENTORY UTILITIES
-- ============================================================================
-- Centralized, robust inventory management for survival mode
-- 
-- NOITA INVENTORY STRUCTURE (all single rows):
-- - inventory_quick: 8 slots total (slots 0-7, y=0)
--   - Slots 0-3: WANDS (entities with AbilityComponent.use_gun_script = true)
--   - Slots 4-7: ITEMS (potions, Kammi, tablets, etc.)
-- - inventory_full: 16 slots total (slots 0-15, y=0)
--   - Slots 0-15: SPELLS (action entities)
-- ============================================================================

local inventory_util = {}

-- ============================================================================
-- CONSTANTS
-- ============================================================================

inventory_util.WAND_SLOTS = { 0, 1, 2, 3 }       -- Slots for wands in inventory_quick
inventory_util.ITEM_SLOTS = { 4, 5, 6, 7 }       -- Slots for items in inventory_quick
inventory_util.MAX_WANDS = 4
inventory_util.MAX_ITEMS = 4
inventory_util.MAX_SPELLS = 16                   -- 16 spell slots (single row)

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================

-- Check if an entity is a wand (has AbilityComponent with use_gun_script)
local function is_wand(entity)
    if not entity or entity == 0 then return false end
    local ability_comp = EntityGetFirstComponentIncludingDisabled(entity, "AbilityComponent")
    if ability_comp and ability_comp ~= 0 then
        return ComponentGetValue2(ability_comp, "use_gun_script") == true
    end
    return false
end

-- Get inventory entity by name
local function get_inventory(player_entity, inventory_name)
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == inventory_name then
            return child
        end
    end
    return nil
end

-- ============================================================================
-- INVENTORY COUNTING
-- ============================================================================

-- Count items in inventory_quick, separating wands from items
-- Returns: { wands = count, items = count, wand_slots = {}, item_slots = {}, all_slots = {} }
function inventory_util.count_quick_inventory(player_entity)
    local result = {
        wands = 0,
        items = 0,
        wand_slots = {},    -- slot -> entity mapping for wands
        item_slots = {},    -- slot -> entity mapping for items
        all_slots = {}      -- slot -> entity mapping for all
    }
    
    local inv_quick = get_inventory(player_entity, "inventory_quick")
    if not inv_quick then
        return result
    end
    
    local children = EntityGetAllChildren(inv_quick) or {}
    for _, item in ipairs(children) do
        local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
        if item_comp and item_comp ~= 0 then
            local slot_x = ComponentGetValue2(item_comp, "inventory_slot")
            result.all_slots[slot_x] = item
            
            if is_wand(item) then
                result.wands = result.wands + 1
                result.wand_slots[slot_x] = item
            else
                result.items = result.items + 1
                result.item_slots[slot_x] = item
            end
        end
    end
    
    return result
end

-- Count spells in inventory_full
-- Returns: { count = number, slots = { [slot] = entity } }
function inventory_util.count_spell_inventory(player_entity)
    local result = {
        count = 0,
        slots = {}  -- slot_x -> entity (single row, y is always 0)
    }
    
    local inv_full = get_inventory(player_entity, "inventory_full")
    if not inv_full then
        return result
    end
    
    local children = EntityGetAllChildren(inv_full) or {}
    for _, item in ipairs(children) do
        local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
        if item_comp and item_comp ~= 0 then
            local slot_x = ComponentGetValue2(item_comp, "inventory_slot")
            if slot_x >= 0 and slot_x < inventory_util.MAX_SPELLS then
                result.slots[slot_x] = item
                result.count = result.count + 1
            end
        end
    end
    
    return result
end

-- ============================================================================
-- SLOT FINDING
-- ============================================================================

-- Find an empty ITEM slot (4-7) in inventory_quick
-- Returns slot number or nil if full
function inventory_util.find_empty_item_slot(player_entity)
    local inv = inventory_util.count_quick_inventory(player_entity)
    
    -- Check if we already have max items
    if inv.items >= inventory_util.MAX_ITEMS then
        print("[Survival] inventory_util: Item slots full (" .. inv.items .. "/" .. inventory_util.MAX_ITEMS .. ")")
        return nil
    end
    
    -- Find first empty item slot
    for _, slot in ipairs(inventory_util.ITEM_SLOTS) do
        if not inv.all_slots[slot] then
            print("[Survival] inventory_util: Found empty item slot " .. slot)
            return slot
        end
    end
    
    print("[Survival] inventory_util: No empty item slot found (all 4-7 occupied)")
    return nil
end

-- Find an empty WAND slot (0-3) in inventory_quick
-- Returns slot number or nil if full
function inventory_util.find_empty_wand_slot(player_entity)
    local inv = inventory_util.count_quick_inventory(player_entity)
    
    -- Check if we already have max wands
    if inv.wands >= inventory_util.MAX_WANDS then
        print("[Survival] inventory_util: Wand slots full (" .. inv.wands .. "/" .. inventory_util.MAX_WANDS .. ")")
        return nil
    end
    
    -- Find first empty wand slot
    for _, slot in ipairs(inventory_util.WAND_SLOTS) do
        if not inv.all_slots[slot] then
            print("[Survival] inventory_util: Found empty wand slot " .. slot)
            return slot
        end
    end
    
    print("[Survival] inventory_util: No empty wand slot found (all 0-3 occupied)")
    return nil
end

-- Find an empty SPELL slot in inventory_full
-- Returns { x = slot_x, y = 0 } or nil if full (y is always 0 for single row)
function inventory_util.find_empty_spell_slot(player_entity)
    local inv = inventory_util.count_spell_inventory(player_entity)
    
    -- Check if we already have max spells
    if inv.count >= inventory_util.MAX_SPELLS then
        print("[Survival] inventory_util: Spell inventory full (" .. inv.count .. "/" .. inventory_util.MAX_SPELLS .. ")")
        return nil
    end
    
    -- Find first empty spell slot (single row, slots 0-15)
    for slot = 0, inventory_util.MAX_SPELLS - 1 do
        if not inv.slots[slot] then
            print("[Survival] inventory_util: Found empty spell slot " .. slot)
            return { x = slot, y = 0 }
        end
    end
    
    print("[Survival] inventory_util: No empty spell slot found")
    return nil
end

-- ============================================================================
-- CAPACITY CHECKS
-- ============================================================================

-- Check if player can receive an item (not a wand)
function inventory_util.can_receive_item(player_entity)
    local inv = inventory_util.count_quick_inventory(player_entity)
    return inv.items < inventory_util.MAX_ITEMS
end

-- Check if player can receive a wand
function inventory_util.can_receive_wand(player_entity)
    local inv = inventory_util.count_quick_inventory(player_entity)
    return inv.wands < inventory_util.MAX_WANDS
end

-- Check if player can receive a spell
function inventory_util.can_receive_spell(player_entity)
    local inv = inventory_util.count_spell_inventory(player_entity)
    return inv.count < inventory_util.MAX_SPELLS
end

-- ============================================================================
-- INVENTORY ACCESS
-- ============================================================================

-- Get the inventory_quick entity
function inventory_util.get_quick_inventory(player_entity)
    return get_inventory(player_entity, "inventory_quick")
end

-- Get the inventory_full entity (spell inventory)
function inventory_util.get_spell_inventory(player_entity)
    return get_inventory(player_entity, "inventory_full")
end

-- ============================================================================
-- DEBUG
-- ============================================================================

-- Print full inventory state for debugging
function inventory_util.debug_print(player_entity)
    local quick = inventory_util.count_quick_inventory(player_entity)
    local spells = inventory_util.count_spell_inventory(player_entity)
    
    print("[Survival] === INVENTORY DEBUG ===")
    print("[Survival] Quick Inventory: " .. quick.wands .. " wands, " .. quick.items .. " items")
    print("[Survival] Spell Inventory: " .. spells.count .. " spells")
    
    print("[Survival] Quick slots:")
    for slot = 0, 7 do
        local entity = quick.all_slots[slot]
        if entity then
            local is_w = is_wand(entity)
            print("[Survival]   Slot " .. slot .. ": " .. tostring(entity) .. " (wand=" .. tostring(is_w) .. ")")
        else
            print("[Survival]   Slot " .. slot .. ": empty")
        end
    end
    print("[Survival] === END DEBUG ===")
end

return inventory_util

