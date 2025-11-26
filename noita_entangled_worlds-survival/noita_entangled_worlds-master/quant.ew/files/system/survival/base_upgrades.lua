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
    
    -- Use kammi_house.give_to_player with is_relocation = true
    -- This properly tracks the Kammi and handles all the inventory logic
    -- It returns false if inventory is full
    if kammi_house then
        local success = kammi_house.give_to_player(player_entity, true)  -- true = is_relocation
        if not success then
            -- Inventory full or other error - give_to_player already showed the message
            return false
        end
        return true
    else
        print("[Survival] ERROR: kammi_house module not available")
        GamePrint("Error: Could not create Kammi item")
        return false
    end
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

