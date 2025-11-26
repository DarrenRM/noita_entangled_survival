-- Base Upgrades System for Survival Mode
-- Provides purchasable upgrades in the base UI
-- 
-- Each upgrade has:
--   id: Unique identifier
--   name: Display name
--   description: Tooltip description
--   icon: Path to icon image
--   cost: Gold cost (0 = free)
--   action: Function to execute when purchased
--
-- To add new upgrades, add them to the UPGRADES table below.

local rpc = net.new_rpc_namespace()

local base_upgrades = {}

-- Reference to kammi_house module (set by survival.lua)
local kammi_house = nil

function base_upgrades.set_kammi_house(kh)
    kammi_house = kh
end

-- ============================================================================
-- UPGRADE DEFINITIONS
-- ============================================================================

-- All available upgrades (2x2 grid = 4 max slots)
local UPGRADES = {
    {
        id = "relocate_base",
        name = "Relocate Base",
        description = "Get another Kammi to place a new base location.",
        icon = "data/ui_gfx/items/safe_haven.png",
        cost = 0,  -- Gold cost (0 for now)
    },
    -- Future upgrades can be added here:
    -- {
    --     id = "expand_storage",
    --     name = "Expand Storage",
    --     description = "Increase base storage capacity by 12 slots.",
    --     icon = "data/ui_gfx/inventory/inventory_box.png",
    --     cost = 500,
    -- },
    -- {
    --     id = "auto_heal",
    --     name = "Healing Aura",
    --     description = "Slowly regenerate health while inside the base.",
    --     icon = "data/ui_gfx/status_indicators/heart.png",
    --     cost = 1000,
    -- },
}

-- Grid configuration
local UPGRADE_COLS = 2
local UPGRADE_ROWS = 2

-- ============================================================================
-- PUBLIC ACCESSORS
-- ============================================================================

function base_upgrades.get_upgrades()
    return UPGRADES
end

function base_upgrades.get_grid_size()
    return UPGRADE_COLS, UPGRADE_ROWS
end

-- ============================================================================
-- PURCHASE SYSTEM
-- ============================================================================

function base_upgrades.purchase(upgrade)
    if not upgrade then return false end
    
    print("[Survival] Purchasing upgrade: " .. upgrade.id)
    
    -- Check if player has enough gold
    if upgrade.cost > 0 then
        local player_entity = ctx.my_player.entity
        local wallet = EntityGetFirstComponentIncludingDisabled(player_entity, "WalletComponent")
        if wallet then
            local gold = ComponentGetValue2(wallet, "money")
            if gold < upgrade.cost then
                GamePrint("Not enough gold! Need " .. upgrade.cost .. "g")
                return false
            end
            -- Deduct gold
            ComponentSetValue2(wallet, "money", gold - upgrade.cost)
            print("[Survival] Deducted " .. upgrade.cost .. "g from player")
        end
    end
    
    -- Execute upgrade action
    local success = base_upgrades.execute_upgrade(upgrade.id)
    
    if success then
        -- Notify other players (for upgrades that affect everyone)
        rpc.upgrade_purchased(upgrade.id)
    end
    
    return success
end

function base_upgrades.execute_upgrade(upgrade_id)
    if upgrade_id == "relocate_base" then
        return base_upgrades.give_relocate_kammi()
    end
    
    -- Add more upgrade handlers here as needed
    -- elseif upgrade_id == "expand_storage" then
    --     return base_upgrades.expand_storage()
    -- elseif upgrade_id == "auto_heal" then
    --     return base_upgrades.enable_auto_heal()
    
    print("[Survival] Unknown upgrade: " .. upgrade_id)
    return false
end

-- ============================================================================
-- UPGRADE IMPLEMENTATIONS
-- ============================================================================

function base_upgrades.give_relocate_kammi()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        GamePrint("Error: Player not found!")
        return false
    end
    
    local x, y = EntityGetTransform(player_entity)
    
    -- Load the indestructible Kammi item (same as the one given at start)
    local kammi = EntityLoad("mods/quant.ew/files/system/survival/entities/safe_haven_indestructible.xml", x, y)
    
    if kammi and kammi ~= 0 then
        -- Tag it so we can track when it's used
        EntityAddTag(kammi, "survival_kammi")
        EntityAddTag(kammi, "survival_relocate_kammi")  -- Mark as relocation kammi
        
        -- Put it in player's inventory
        local children = EntityGetAllChildren(player_entity) or {}
        for _, child in ipairs(children) do
            if EntityGetName(child) == "inventory_quick" then
                EntityAddChild(child, kammi)
                
                -- Find an empty slot (slots 4-7 are item slots)
                local empty_slot = find_empty_quick_slot(player_entity)
                if not empty_slot then
                    -- No room, drop it on the ground instead
                    EntityRemoveFromParent(kammi)
                    EntitySetTransform(kammi, x, y - 10)
                    GamePrint("Inventory full! Kammi dropped on ground.")
                    return true  -- Still counts as success
                end
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(kammi, "ItemComponent")
                if item_comp then
                    ComponentSetValue2(item_comp, "inventory_slot", empty_slot, 0)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                end
                
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(kammi, "enabled_in_inventory", true)
                
                -- Track this Kammi in kammi_house module
                if kammi_house then
                    kammi_house.track_kammi(kammi)
                end
                
                print("[Survival] Relocate Kammi given to player")
                GamePrint("Received Kammi! Throw it to relocate your base.")
                return true
            end
        end
    else
        print("[Survival] ERROR: Failed to load Kammi entity for relocation")
        GamePrint("Error: Could not create Kammi item")
    end
    
    return false
end

-- Helper function to find empty inventory slot
function find_empty_quick_slot(player_entity)
    local used_slots = {}
    
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    local slot = ComponentGetValue2(item_comp, "inventory_slot")
                    used_slots[slot] = true
                end
            end
            break
        end
    end
    
    -- Try item slots first (4-7), then wand slots (0-3) as fallback
    for slot = 4, 7 do
        if not used_slots[slot] then
            return slot
        end
    end
    for slot = 0, 3 do
        if not used_slots[slot] then
            return slot
        end
    end
    
    return nil  -- No empty slots
end

-- ============================================================================
-- RPC FUNCTIONS (for multiplayer sync)
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.upgrade_purchased(upgrade_id)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player purchased an upgrade
        local player_data = ctx.players[ctx.rpc_peer_id]
        local player_name = player_data and player_data.name or "Player"
        
        -- Find upgrade name for display
        local upgrade_name = upgrade_id
        for _, upgrade in ipairs(UPGRADES) do
            if upgrade.id == upgrade_id then
                upgrade_name = upgrade.name
                break
            end
        end
        
        GamePrint(player_name .. " purchased: " .. upgrade_name)
    end
end

return base_upgrades

