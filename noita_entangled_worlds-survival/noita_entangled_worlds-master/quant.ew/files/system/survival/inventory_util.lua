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
        return nil
    end
    
    -- Find first empty item slot
    for _, slot in ipairs(inventory_util.ITEM_SLOTS) do
        if not inv.all_slots[slot] then
            return slot
        end
    end
    
    return nil
end

-- Find an empty WAND slot (0-3) in inventory_quick
-- Returns slot number or nil if full
function inventory_util.find_empty_wand_slot(player_entity)
    local inv = inventory_util.count_quick_inventory(player_entity)
    
    -- Check if we already have max wands
    if inv.wands >= inventory_util.MAX_WANDS then
        return nil
    end
    
    -- Find first empty wand slot
    for _, slot in ipairs(inventory_util.WAND_SLOTS) do
        if not inv.all_slots[slot] then
            return slot
        end
    end
    
    return nil
end

-- Find an empty SPELL slot in inventory_full
-- Returns { x = slot_x, y = 0 } or nil if full (y is always 0 for single row)
function inventory_util.find_empty_spell_slot(player_entity)
    local inv = inventory_util.count_spell_inventory(player_entity)
    
    -- Check if we already have max spells
    if inv.count >= inventory_util.MAX_SPELLS then
        return nil
    end
    
    -- Find first empty spell slot (single row, slots 0-15)
    for slot = 0, inventory_util.MAX_SPELLS - 1 do
        if not inv.slots[slot] then
            return { x = slot, y = 0 }
        end
    end
    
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
-- VANILLA ITEM DETECTION
-- ============================================================================

-- Check if there's a vanilla pickable item nearby that would show an E prompt
-- This is used to suppress our custom prompts when vanilla items are nearby
-- Returns true if we should suppress our prompt
-- @param player_x: Player X position
-- @param player_y: Player Y position
-- @param search_radius: Optional radius to search (default 25)
function inventory_util.is_vanilla_pickup_nearby(player_x, player_y, search_radius)
    search_radius = search_radius or 25
    
    -- Helper to check for enabled physics
    local function has_physics(entity)
        local phys = EntityGetComponent(entity, "PhysicsBodyComponent")
        if phys and #phys > 0 then return true end
        
        local simple = EntityGetComponent(entity, "SimplePhysicsComponent")
        if simple and #simple > 0 then return true end
        
        return false
    end
    
    -- Check wands on ground
    local wands = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "wand") or {}
    for _, wand in ipairs(wands) do
        if has_physics(wand) then
            return true
        end
    end
    
    -- Check spell cards on ground
    local spells = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "card_action") or {}
    for _, spell in ipairs(spells) do
        if has_physics(spell) then
            return true
        end
    end
    
    -- Check items (using item_pickup and item_physics tags)
    -- Standard items usually have item_pickup, but some might only have item_physics
    local pickups = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "item_pickup") or {}
    local physics_items = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "item_physics") or {}
    
    -- Combine lists (handle duplicates by checking tag in loop)
    local all_items = {}
    for _, item in ipairs(pickups) do table.insert(all_items, item) end
    for _, item in ipairs(physics_items) do table.insert(all_items, item) end
    
    for _, item in ipairs(all_items) do
        -- Skip our own dropped backpacks
        if EntityHasTag(item, "survival_dropped_backpack") then
            goto continue
        end
        
        if has_physics(item) then
            local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
            if item_comp then
                local is_pickable = ComponentGetValue2(item_comp, "is_pickable")
                if is_pickable then
                    return true
                end
            end
        end
        
        ::continue::
    end
    
    return false
end

-- Check if there's a dropped backpack nearby
-- Used to give dropped backpacks priority over base inventory prompts
-- @param player_x: Player X position
-- @param player_y: Player Y position
-- @param search_radius: Optional radius to search (default 25, same as vanilla pickup)
function inventory_util.is_dropped_backpack_nearby(player_x, player_y, search_radius)
    search_radius = search_radius or 25
    
    local backpacks = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "survival_dropped_backpack") or {}
    return #backpacks > 0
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

