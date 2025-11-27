-- Base Upgrades System for Survival Mode
-- Provides purchasable upgrades in the base UI
-- 
-- Each upgrade has:
--   id: Unique identifier
--   name: Display name
--   description: Tooltip description
--   icon: Path to icon image
--   cost: Gold cost
--   tier: Required holy mountain tier to unlock (1-7)
--   action: Function to execute when purchased
--
-- TIER SYSTEM (LOCAL per player, except tier 7):
-- Each player unlocks their own upgrades as THEY reach Holy Mountains:
--   Tier 1: First Holy Mountain (after Coal Mines) - Kammi house
--   Tier 2: Second Holy Mountain (after Snowy Depths)
--   Tier 3: Third Holy Mountain (after Hiisi Base)
--   Tier 4: Fourth Holy Mountain (after Underground Jungle)
--   Tier 5: Fifth Holy Mountain (after The Vault)
--   Tier 6: Sixth Holy Mountain (after Temple of the Art)
--   Tier 7: Seventh Holy Mountain (before boss) - SHARED when ANY player reaches
--
-- The Kammi house is NOT given at start - players must reach HM1 and purchase it.

local rpc = net.new_rpc_namespace()

local base_upgrades = {}

-- Reference to kammi_house module (set by survival.lua)
local kammi_house = nil

function base_upgrades.set_kammi_house(kh)
    kammi_house = kh
end

-- ============================================================================
-- TIER TRACKING (LOCAL per player, except tier 7)
-- ============================================================================

-- Track which specific tiers have been unlocked (NOT sequential - based on actual HM visited)
-- Format: { [tier] = true } for each unlocked tier
local unlocked_tiers = {}

-- Track if tier 7 was unlocked by ANY player (shared unlock)
local tier_7_shared_unlocked = false

-- Save/load tiers to Globals for persistence
local function save_tier_to_globals()
    -- Serialize unlocked_tiers to comma-separated string
    local tiers = {}
    for tier, _ in pairs(unlocked_tiers) do
        table.insert(tiers, tostring(tier))
    end
    local tiers_str = table.concat(tiers, ",")
    GlobalsSetValue("survival_unlocked_tiers", tiers_str)
    GlobalsSetValue("survival_tier_7_shared", tier_7_shared_unlocked and "1" or "0")
end

local function load_tier_from_globals()
    -- Load unlocked_tiers from comma-separated string
    local tiers_str = GlobalsGetValue("survival_unlocked_tiers", "")
    unlocked_tiers = {}

    if tiers_str ~= "" then
        for tier_str in string.gmatch(tiers_str, "[^,]+") do
            local tier = tonumber(tier_str)
            if tier then
                unlocked_tiers[tier] = true
            end
        end
    end

    -- Also check for legacy single-tier format and migrate if needed
    local legacy_tier = tonumber(GlobalsGetValue("survival_upgrade_tier", "0")) or 0
    if legacy_tier > 0 and next(unlocked_tiers) == nil then
        -- Migrate: old system assumed sequential unlocks, so unlock all tiers up to legacy_tier
        for i = 1, legacy_tier do
            unlocked_tiers[i] = true
        end
        save_tier_to_globals()
        print("[Survival] Migrated legacy tier " .. legacy_tier .. " to new format")
    end

    tier_7_shared_unlocked = GlobalsGetValue("survival_tier_7_shared", "0") == "1"

    local count = 0
    for _ in pairs(unlocked_tiers) do count = count + 1 end
    print("[Survival] Loaded " .. count .. " unlocked tiers (tier 7 shared: " .. tostring(tier_7_shared_unlocked) .. ")")
end

-- Called by holy_mountain_upgrades when THIS player reaches a new holy mountain
-- holy_mountain_number is the ACTUAL HM tier (1-7) based on depth, NOT visit order
function base_upgrades.on_holy_mountain_reached(holy_mountain_number)
    if not unlocked_tiers[holy_mountain_number] then
        unlocked_tiers[holy_mountain_number] = true
        save_tier_to_globals()
        print("[Survival] Upgrade tier " .. holy_mountain_number .. " unlocked!")
    end
end

-- Called when ANY player reaches holy mountain 7 (shared unlock)
function base_upgrades.on_tier_7_shared_unlock()
    if not tier_7_shared_unlocked then
        tier_7_shared_unlocked = true
        save_tier_to_globals()
        print("[Survival] Tier 7 shared unlock activated!")
    end
end

-- Check if tier 7 is unlocked (either locally or via shared)
function base_upgrades.is_tier_7_available()
    return unlocked_tiers[7] or tier_7_shared_unlocked
end

-- Get the highest unlocked tier (for compatibility)
function base_upgrades.get_unlocked_tier()
    local highest = 0
    for tier, _ in pairs(unlocked_tiers) do
        if tier > highest then
            highest = tier
        end
    end
    return highest
end

-- Check if a specific tier is unlocked
function base_upgrades.is_tier_unlocked(tier)
    if tier == 7 then
        return unlocked_tiers[7] or tier_7_shared_unlocked
    end
    return unlocked_tiers[tier] == true
end

-- Initialize (load tier from persistence)
function base_upgrades.initialize()
    load_tier_from_globals()
end

-- ============================================================================
-- UPGRADE DEFINITIONS (1x7 grid - one per holy mountain)
-- ============================================================================

-- ============================================================================
-- UPGRADE DEFINITIONS (1x6 grid - one per holy mountain)
-- ============================================================================
-- These upgrades unlock at each Holy Mountain. When clicked, they open a
-- "Select One" UI where players choose from 3 reward options (spells/perks).
-- After choosing, the upgrade slot shows the chosen item's icon and allows
-- rebuy for 100g. See upgrade_rewards.lua for the reward options.
--
-- The icon shown here is the INITIAL icon before the player makes a choice.
-- Once they choose, upgrade_rewards.lua handles showing the chosen item's icon.

local UPGRADES = {
    {
        id = "digging_tool",
        name = "Digging Tool",
        description = "Choose a digging spell to help you explore.",
        icon = "data/ui_gfx/gun_actions/digger.png",  -- Digging Bolt icon as default
        tier = 1,
        locked_desc = "Reach the first Holy Mountain",
    },
    {
        id = "tier_2_upgrade",
        name = "Homing Technology",
        description = "Choose from rotate towards foes, short range homing, or projectile area teleport.",
        icon = "data/ui_gfx/gun_actions/homing_rotate.png",  -- From HOMING_ROTATE spell
        tier = 2,
        locked_desc = "Reach Holy Mountain #2",
    },
    {
        id = "tier_3_upgrade",
        name = "Room Clearing",
        description = "Choose from luminous drill with timer, long distance cast, or destruction.",
        icon = "data/ui_gfx/gun_actions/luminous_drill_timer.png",  -- From LASER_LUMINOUS_DRILL spell
        tier = 3,
        locked_desc = "Reach Holy Mountain #3",
    },
    {
        id = "tier_4_upgrade",
        name = "Resistances",
        description = "Choose from fire immunity, toxic sludge immunity, or explosion immunity.",
        icon = "data/ui_gfx/perk_icons/protection_radioactivity.png",  -- From PROTECTION_RADIOACTIVITY perk
        tier = 4,
        locked_desc = "Reach Holy Mountain #4",
    },
    {
        id = "tier_5_upgrade",
        name = "Wand Building",
        description = "Choose from add mana, reduce recharge time, or bloodlust.",
        icon = "data/ui_gfx/gun_actions/mana.png",  -- From MANA_REDUCE spell (uses same icon as MANA)
        tier = 5,
        locked_desc = "Reach Holy Mountain #5",
    },
    {
        id = "tier_6_upgrade",
        name = "Wand Upgrades",
        description = "Choose from faster wands, extra wand capacity, or no more knockback.",
        icon = "data/ui_gfx/perk_icons/faster_wands.png",  -- From FASTER_WANDS perk
        tier = 6,
        locked_desc = "Reach Holy Mountain #6",
    },
}
-- Note: Tier 7 upgrade removed - may be auto-triggered later

-- Grid configuration (1 row, 6 columns for first 6 holy mountains)
-- Note: HM7 upgrade removed - will be triggered automatically
local UPGRADE_COLS = 6
local UPGRADE_ROWS = 1

-- Relocate upgrade - always unlocked, appears in separate section
local RELOCATE_UPGRADE = {
    id = "relocate_kammi",
    name = "Kammi",
    description = "Get a Kammi to place or relocate your team's base.",
    icon = "data/ui_gfx/items/safe_haven.png",
    cost = 350,
    always_unlocked = true,  -- No tier requirement
}

-- ============================================================================
-- PUBLIC ACCESSORS
-- ============================================================================

-- Get all upgrades (including locked ones)
function base_upgrades.get_upgrades()
    return UPGRADES
end

-- Check if a specific upgrade is unlocked based on tier
-- NOTE: Upgrades are unlocked by visiting the SPECIFIC holy mountain, not sequentially
function base_upgrades.is_upgrade_unlocked(upgrade)
    if not upgrade then return false end
    local required_tier = upgrade.tier or 1

    -- Tier 7 has special handling - unlocked if player reached it OR if shared unlock is active
    if required_tier == 7 then
        return unlocked_tiers[7] or tier_7_shared_unlocked
    end

    -- Check if this specific tier has been unlocked
    return unlocked_tiers[required_tier] == true
end

-- Check if an upgrade is available for purchase (unlocked AND meets special conditions)
function base_upgrades.is_upgrade_available(upgrade)
    if not upgrade then return false end
    
    -- First check if tier is unlocked
    if not base_upgrades.is_upgrade_unlocked(upgrade) then
        return false
    end
    
    -- Check if upgrade requires base to exist
    if upgrade.requires_base then
        if not (kammi_house and kammi_house.is_placed()) then
            return false
        end
    end
    
    return true
end

-- Get the reason an upgrade is not available (for UI display)
function base_upgrades.get_unavailable_reason(upgrade)
    if not upgrade then return "Unknown upgrade" end
    
    -- Check tier lock first
    if not base_upgrades.is_upgrade_unlocked(upgrade) then
        return upgrade.locked_desc or ("Reach Holy Mountain #" .. (upgrade.tier or 1))
    end
    
    -- Check if requires base
    if upgrade.requires_base and not (kammi_house and kammi_house.is_placed()) then
        return "Place your base first"
    end
    
    return nil  -- Available
end

-- Get only upgrades that are currently unlocked
function base_upgrades.get_available_upgrades()
    local available = {}
    for _, upgrade in ipairs(UPGRADES) do
        if base_upgrades.is_upgrade_unlocked(upgrade) then
            table.insert(available, upgrade)
        end
    end
    return available
end

-- Get upgrades with their unlock status (for UI display)
-- Returns: { upgrade, is_unlocked, locked_reason }
function base_upgrades.get_upgrades_with_status()
    local result = {}
    for _, upgrade in ipairs(UPGRADES) do
        local is_unlocked = base_upgrades.is_upgrade_unlocked(upgrade)
        local locked_reason = nil
        if not is_unlocked then
            locked_reason = upgrade.locked_desc or ("Reach Holy Mountain #" .. (upgrade.tier or 1) .. " to unlock")
        end
        table.insert(result, {
            upgrade = upgrade,
            is_unlocked = is_unlocked,
            locked_reason = locked_reason,
        })
    end
    return result
end

function base_upgrades.get_grid_size()
    return UPGRADE_COLS, UPGRADE_ROWS
end

-- Get the relocate upgrade (always unlocked, separate section)
function base_upgrades.get_relocate_upgrade()
    return RELOCATE_UPGRADE
end

-- Check if relocate upgrade is available (always true)
function base_upgrades.is_relocate_available()
    return true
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
    if upgrade_id == "relocate_kammi" then
        return base_upgrades.give_kammi()
    elseif upgrade_id == "extra_spell_slot" then
        return base_upgrades.add_spell_slots()
    elseif upgrade_id == "potion_refill" then
        return base_upgrades.refill_potions()
    elseif upgrade_id == "health_boost" then
        return base_upgrades.add_health_boost()
    elseif upgrade_id == "gold_multiplier" then
        return base_upgrades.enable_gold_multiplier()
    elseif upgrade_id == "respawn_protection" then
        return base_upgrades.enable_respawn_protection()
    elseif upgrade_id == "wand_capacity" then
        return base_upgrades.add_wand_capacity()
    end
    
    print("[Survival] Unknown upgrade: " .. upgrade_id)
    return false
end

-- ============================================================================
-- UPGRADE IMPLEMENTATIONS
-- ============================================================================

-- Tier 1: Kammi - Give the player a Kammi (initial or relocation depending on base state)
function base_upgrades.give_kammi()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        GamePrint("Error: Player not found!")
        return false
    end
    
    if kammi_house then
        -- If base already exists, this is a relocation Kammi
        -- If no base yet, this is an initial placement Kammi
        local is_relocation = kammi_house.is_placed()
        local success = kammi_house.give_to_player(player_entity, is_relocation)
        if not success then
            return false
        end
        return true
    else
        print("[Survival] ERROR: kammi_house module not available")
        GamePrint("Error: Could not create Kammi item")
        return false
    end
end

-- Tier 2: Spell Pouch - Increase spell inventory (placeholder)
function base_upgrades.add_spell_slots()
    GamePrint("Spell Pouch upgrade purchased!")
    -- TODO: Implement spell slot increase
    -- This would require modifying the player's inventory_full size
    print("[Survival] Spell Pouch upgrade - implementation pending")
    return true
end

-- Tier 2: Flask Refill - Refill all flasks
function base_upgrades.refill_potions()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        GamePrint("Error: Player not found!")
        return false
    end
    
    -- Find player's inventory_quick (where flasks are held)
    local inventory = EntityGetFirstComponentIncludingDisabled(player_entity, "InventoryGuiComponent")
    local children = EntityGetAllChildren(player_entity) or {}
    
    local refilled_count = 0
    for _, child_entity in ipairs(children) do
        if EntityGetName(child_entity) == "inventory_quick" then
            local items = EntityGetAllChildren(child_entity) or {}
            for _, item in ipairs(items) do
                local material_inv = EntityGetFirstComponentIncludingDisabled(item, "MaterialInventoryComponent")
                if material_inv then
                    -- This is a flask/potion - refill it
                    local count_per_material = ComponentGetValue2(material_inv, "count_per_material_type")
                    if count_per_material then
                        -- Find the first non-zero material and refill it to max (1000)
                        for mat_idx, count in ipairs(count_per_material) do
                            if count > 0 then
                                count_per_material[mat_idx] = 1000  -- Full flask
                                refilled_count = refilled_count + 1
                                break
                            end
                        end
                        ComponentSetValue2(material_inv, "count_per_material_type", count_per_material)
                    end
                end
            end
        end
    end
    
    if refilled_count > 0 then
        GamePrint("Refilled " .. refilled_count .. " flask(s)!")
    else
        GamePrint("No flasks to refill!")
    end
    
    print("[Survival] Flask Refill - refilled " .. refilled_count .. " flasks")
    return true
end

-- Tier 3: Vitality Blessing - Permanent HP boost
function base_upgrades.add_health_boost()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        GamePrint("Error: Player not found!")
        return false
    end
    
    local damage_model = EntityGetFirstComponentIncludingDisabled(player_entity, "DamageModelComponent")
    if damage_model then
        local max_hp = ComponentGetValue2(damage_model, "max_hp")
        local current_hp = ComponentGetValue2(damage_model, "hp")
        local new_max_hp = max_hp + 0.25  -- 25 HP (in Noita units, 1 heart = 0.04)
        
        ComponentSetValue2(damage_model, "max_hp", new_max_hp)
        ComponentSetValue2(damage_model, "hp", current_hp + 0.25)  -- Also heal the new amount
        
        GamePrint("Max HP increased by 25!")
        print("[Survival] Vitality Blessing: max_hp " .. max_hp .. " -> " .. new_max_hp)
        return true
    end
    
    GamePrint("Error: Could not apply health boost")
    return false
end

-- Tier 4: Gold Sense - More gold drops (placeholder - requires perk-like effect)
function base_upgrades.enable_gold_multiplier()
    GamePrint("Gold Sense upgrade purchased!")
    -- TODO: Implement gold multiplier
    -- This would require adding a game effect or modifying enemy drop tables
    GlobalsSetValue("survival_gold_multiplier", "1")
    print("[Survival] Gold Sense upgrade - implementation pending")
    return true
end

-- Tier 5: Guardian Angel - Longer respawn invincibility (placeholder)
function base_upgrades.enable_respawn_protection()
    GamePrint("Guardian Angel upgrade purchased!")
    -- This will be checked by survival.lua during respawn
    GlobalsSetValue("survival_respawn_protection", "1")
    print("[Survival] Guardian Angel upgrade enabled")
    return true
end

-- Tier 6: Arcane Mastery - Wand capacity boost (placeholder)
function base_upgrades.add_wand_capacity()
    GamePrint("Arcane Mastery upgrade purchased!")
    -- TODO: Implement wand capacity increase
    -- This would require modifying wand entities
    GlobalsSetValue("survival_wand_capacity_boost", "1")
    print("[Survival] Arcane Mastery upgrade - implementation pending")
    return true
end

-- Tier 7: Soul Bond - Team revive system (placeholder)
function base_upgrades.enable_team_revive()
    GamePrint("Soul Bond upgrade purchased!")
    -- TODO: Implement team revive system
    -- This would require significant death handling changes
    GlobalsSetValue("survival_team_revive", "1")
    print("[Survival] Soul Bond upgrade - implementation pending")
    return true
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


