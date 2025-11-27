-- Base Storage System for Survival Mode
-- Provides a shared inventory storage at the Kammi house base
-- Players can deposit items by dropping them inside the house
-- Players can withdraw items via a 6x6 inventory UI (press E inside house)
--
-- The UI also displays the Upgrades section (from base_upgrades.lua)

local rpc = net.new_rpc_namespace()

-- Use centralized inventory utilities
local inventory_util = dofile_once("mods/quant.ew/files/system/survival/inventory_util.lua")

local base_storage = {}

-- Reference to other modules (set by survival.lua)
local kammi_house = nil
local base_upgrades = nil
local dropped_backpack_module = nil  -- Reference to dropped_backpack for side-by-side UI
local upgrade_rewards = nil  -- Reference to upgrade_rewards for selection UI

-- Storage state (persists per session, synced across players)
-- MUST be defined before functions that use it
local storage_state = {
    items = {},  -- Array of {action_id, ui_sprite, item_type, filename}
    max_items = 36,  -- 6x6 grid
    loaded_from_persistence = false,  -- Track if we loaded from Globals
}

-- JSON-like serialization for persistence (simple format for Globals)
local function serialize_storage_for_persistence()
    local parts = {}
    for i, item in ipairs(storage_state.items) do
        -- Format: item_type|action_id|ui_sprite|item_name|filename|material|material_amount
        local item_str = (item.item_type or "") .. "|" ..
                        (item.action_id or "") .. "|" ..
                        (item.ui_sprite or "") .. "|" ..
                        (item.item_name or "") .. "|" ..
                        (item.filename or "") .. "|" ..
                        (item.material or "") .. "|" ..
                        tostring(item.material_amount or 0)
        table.insert(parts, item_str)
    end
    return table.concat(parts, ";")
end

local function deserialize_storage_from_persistence(data_str)
    local items = {}
    if not data_str or data_str == "" then
        return items
    end
    
    for item_str in string.gmatch(data_str, "[^;]+") do
        local parts = {}
        for part in string.gmatch(item_str, "[^|]*") do
            table.insert(parts, part)
        end
        
        if #parts >= 7 then
            local item = {
                item_type = parts[1] ~= "" and parts[1] or nil,
                action_id = parts[2] ~= "" and parts[2] or nil,
                ui_sprite = parts[3] ~= "" and parts[3] or nil,
                item_name = parts[4] ~= "" and parts[4] or nil,
                filename = parts[5] ~= "" and parts[5] or nil,
                material = parts[6] ~= "" and parts[6] or nil,
                material_amount = tonumber(parts[7]) or 0,
            }
            table.insert(items, item)
        end
    end
    
    return items
end

-- Save storage to Globals (for persistence across save/reload)
local function save_storage_to_globals()
    local data_str = serialize_storage_for_persistence()
    GlobalsSetValue("survival_base_storage", data_str)
    GlobalsSetValue("survival_base_storage_count", tostring(#storage_state.items))
    -- Verbose logging removed
end

-- Load storage from Globals
local function load_storage_from_globals()
    local data_str = GlobalsGetValue("survival_base_storage", "")
    if data_str ~= "" then
        storage_state.items = deserialize_storage_from_persistence(data_str)
        storage_state.loaded_from_persistence = true
        print("[Survival] Loaded " .. #storage_state.items .. " items from persistence")
        return true
    end
    return false
end

-- UI state
local ui_open = false
local gui = nil

-- Grid configuration (6x6)
local GRID_COLS = 6
local GRID_ROWS = 6
local SLOT_SIZE = 18
local SLOT_PADDING = 1

-- Upgrade grid uses more spacing
local UPGRADE_SLOT_PADDING = 3

-- Deposit check interval (frames)
local DEPOSIT_CHECK_INTERVAL = 30  -- Check every 0.5 seconds
local last_deposit_check = 0

function base_storage.set_kammi_house(kh)
    kammi_house = kh
end

function base_storage.set_base_upgrades(bu)
    base_upgrades = bu
end

function base_storage.set_dropped_backpack(db)
    dropped_backpack_module = db
end

function base_storage.set_upgrade_rewards(ur)
    upgrade_rewards = ur
end

-- Initialize storage (load from persistence or request sync)
function base_storage.initialize()
    if ctx.is_host then
        -- Host loads from persistence
        if load_storage_from_globals() then
            print("[Survival] Host loaded storage from persistence")
        else
            print("[Survival] Host has no persisted storage (new game)")
        end
    else
        -- Non-host requests sync from host after a short delay
        -- (to ensure host is ready)
        print("[Survival] Non-host will request storage sync")
    end
end

-- Called by non-host players to request sync (should be called after a delay)
function base_storage.request_sync_from_host()
    if not ctx.is_host then
        print("[Survival] Requesting storage sync from host...")
        rpc.request_storage_sync()
    end
end

-- Broadcast full storage to all players (called by host after changes)
function base_storage.broadcast_full_sync()
    if ctx.is_host then
        rpc.sync_full_storage(storage_state.items)
        save_storage_to_globals()
    end
end

-- Build spell lookup table (same approach as EZWand.lua)
local spell_lookup = {}

-- Action type names for display
local ACTION_TYPE_NAMES = {
    [0] = "$inventory_actiontype_projectile",      -- ACTION_TYPE_PROJECTILE
    [1] = "$inventory_actiontype_staticprojectile", -- ACTION_TYPE_STATIC_PROJECTILE
    [2] = "$inventory_actiontype_modifier",         -- ACTION_TYPE_MODIFIER
    [3] = "$inventory_actiontype_drawmany",         -- ACTION_TYPE_DRAW_MANY
    [4] = "$inventory_actiontype_material",         -- ACTION_TYPE_MATERIAL
    [5] = "$inventory_actiontype_other",            -- ACTION_TYPE_OTHER
    [6] = "$inventory_actiontype_utility",          -- ACTION_TYPE_UTILITY
    [7] = "$inventory_actiontype_passive",          -- ACTION_TYPE_PASSIVE
}

-- Action type icons
local ACTION_TYPE_ICONS = {
    [0] = "data/ui_gfx/inventory/item_bg_projectile.png",
    [1] = "data/ui_gfx/inventory/item_bg_static_projectile.png",
    [2] = "data/ui_gfx/inventory/item_bg_modifier.png",
    [3] = "data/ui_gfx/inventory/item_bg_draw_many.png",
    [4] = "data/ui_gfx/inventory/item_bg_material.png",
    [5] = "data/ui_gfx/inventory/item_bg_other.png",
    [6] = "data/ui_gfx/inventory/item_bg_utility.png",
    [7] = "data/ui_gfx/inventory/item_bg_passive.png",
}

-- Store the full actions table for random spell generation
local all_actions = nil

local function init_spell_lookup()
    if next(spell_lookup) then return end  -- Already initialized
    
    dofile_once("data/scripts/gun/gun_actions.lua")
    if actions then
        all_actions = actions  -- Keep reference for random spell generation
        for i, action in ipairs(actions) do
            spell_lookup[action.id] = {
                icon = action.sprite,
                type = action.type,
                name = action.name,
                description = action.description or "",
                mana = action.mana or 0,
                max_uses = action.max_uses or -1,
                price = action.price or 0,
                spawn_level = action.spawn_level or "",
                spawn_probability = action.spawn_probability or "",
            }
        end
        print("[Survival] Base storage: Spell lookup initialized with " .. #actions .. " spells")
    end
end

-- Get a friendly display name for an item (uses spell_lookup for spells)
local function get_friendly_name(item_data)
    if not item_data then return "Item" end
    
    -- For spells, use spell_lookup to get the proper name
    if item_data.item_type == "spell" and item_data.action_id and item_data.action_id ~= "" then
        init_spell_lookup()
        local lookup = spell_lookup[item_data.action_id]
        if lookup and lookup.name then
            -- Translate if it's a localization key (starts with $)
            local name = lookup.name
            if name:sub(1,1) == "$" then
                name = GameTextGetTranslatedOrNot(name)
            end
            return name
        end
        -- Fallback to action_id if lookup fails
        return item_data.action_id
    end
    
    -- For potions, show material name
    if item_data.material and item_data.material ~= "" then
        local mat_name = GameTextGetTranslatedOrNot("$mat_" .. item_data.material)
        if mat_name and mat_name ~= "" and mat_name ~= "$mat_" .. item_data.material then
            return "Flask of " .. mat_name
        end
    end
    
    -- For other items, use item_name and translate if needed
    local display_name = item_data.item_name or "Item"
    if display_name:sub(1,1) == "$" then
        display_name = GameTextGetTranslatedOrNot(display_name)
    end
    
    return display_name
end

-- Get spells that can spawn at a given tier
local function get_spells_for_tier(tier)
    init_spell_lookup()
    if not all_actions then return {} end
    
    local valid_spells = {}
    
    for _, action in ipairs(all_actions) do
        if action.spawn_level and action.spawn_level ~= "" then
            -- Parse spawn_level string (e.g., "0,1,2,3")
            local levels = {}
            for level in string.gmatch(action.spawn_level, "([^,]+)") do
                levels[tonumber(level)] = true
            end
            
            -- Check if this spell can spawn at the requested tier
            if levels[tier] then
                table.insert(valid_spells, action)
            end
        end
    end
    
    return valid_spells
end

-- Generate random starter spells for the base
function base_storage.generate_starter_spells(count)
    count = count or 3
    
    -- Use world seed for consistency
    local x, y = 0, 0
    if kammi_house then
        local pos = kammi_house.get_position()
        if pos then
            x, y = pos.x, pos.y
        end
    end
    SetRandomSeed(x + GameGetFrameNum(), y + 12345)
    
    -- Get tier 0 and tier 1 spells
    local tier0_spells = get_spells_for_tier(0)
    local tier1_spells = get_spells_for_tier(1)
    
    print("[Survival] Found " .. #tier0_spells .. " tier 0 spells, " .. #tier1_spells .. " tier 1 spells")
    
    if #tier0_spells == 0 then
        print("[Survival] WARNING: No tier 0 spells found!")
        return
    end
    
    local added_count = 0
    for i = 1, count do
        -- 20% chance for tier 1, 80% chance for tier 0
        local use_tier1 = Random(1, 100) <= 20 and #tier1_spells > 0
        local spell_pool = use_tier1 and tier1_spells or tier0_spells
        
        if #spell_pool > 0 then
            local random_spell = spell_pool[Random(1, #spell_pool)]
            
            -- Create item data for storage
            local item_data = {
                item_type = "spell",
                action_id = random_spell.id,
                ui_sprite = random_spell.sprite or "",
                item_name = random_spell.name or "",
                filename = "",
                material = "",
                material_amount = 0,
            }
            
            -- Add to storage
            if #storage_state.items < storage_state.max_items then
                table.insert(storage_state.items, item_data)
                added_count = added_count + 1
                
                local tier_str = use_tier1 and "tier 1" or "tier 0"
                print("[Survival] Added starter spell: " .. random_spell.id .. " (" .. tier_str .. ")")
            end
        end
    end
    
    return added_count
end

-- Called when house is first placed (by kammi_house module)
function base_storage.on_house_placed()
    -- Only generate starter spells if storage is empty (first time setup)
    -- and only on host (host is authoritative for storage)
    if ctx.is_host and #storage_state.items == 0 then
        local added = base_storage.generate_starter_spells(3)
        if added and added > 0 then
            -- Broadcast to all players and save to persistence
            base_storage.broadcast_full_sync()
        end
    end
end

-- ============================================================================
-- DEPOSIT SYSTEM (Detect items dropped in inventory zones)
-- ============================================================================

-- Debug flag (set to true to enable verbose logging)
local DEBUG_DEPOSITS = false
local last_debug_frame = 0

function base_storage.check_for_deposits()
    local current_frame = GameGetFrameNum()
    if current_frame - last_deposit_check < DEPOSIT_CHECK_INTERVAL then
        return
    end
    last_deposit_check = current_frame
    
    -- Get house position and zones from kammi_house (using direct reference)
    if not kammi_house then
        if DEBUG_DEPOSITS and current_frame - last_debug_frame > 120 then
            last_debug_frame = current_frame
            print("[Survival] DEBUG: kammi_house module not set!")
        end
        return
    end
    
    local house_pos = kammi_house.get_position()
    local zones = kammi_house.get_zones()
    
    -- Debug logging (only every 2 seconds to avoid spam)
    if DEBUG_DEPOSITS and current_frame - last_debug_frame > 120 then
        last_debug_frame = current_frame
        if not house_pos then
            print("[Survival] DEBUG: house_pos is nil - house not placed?")
        else
            print("[Survival] DEBUG: house_pos = " .. house_pos.x .. ", " .. house_pos.y)
        end
        if not zones then
            print("[Survival] DEBUG: zones is nil")
        elseif zones.inventory then
            print("[Survival] DEBUG: zones.inventory = x:" .. zones.inventory.x_min .. " to " .. zones.inventory.x_max .. 
                  " y:" .. zones.inventory.y_min .. " to " .. zones.inventory.y_max)
        end
    end
    
    if not house_pos or not zones or not zones.inventory then
        return
    end
    
    -- Define deposit area (single inventory zone covering house interior)
    local deposit_zones = { zones.inventory }
    
    -- Find items that can be deposited
    local deposited_any = false
    
    -- Check for spell cards (card_action tag)
    local spells = EntityGetWithTag("card_action") or {}
    for _, spell_id in ipairs(spells) do
        if base_storage.try_deposit_item(spell_id, house_pos, deposit_zones, "spell") then
            deposited_any = true
        end
    end
    
    -- Check for wands
    local wands = EntityGetWithTag("wand") or {}
    for _, wand_id in ipairs(wands) do
        if base_storage.try_deposit_item(wand_id, house_pos, deposit_zones, "wand") then
            deposited_any = true
        end
    end
    
    -- Check for physics items (potions, etc)
    local items = EntityGetWithTag("item_physics") or {}
    for _, item_id in ipairs(items) do
        -- Skip wands (already handled) and items without MaterialInventoryComponent
        if not EntityHasTag(item_id, "wand") then
            if base_storage.try_deposit_item(item_id, house_pos, deposit_zones, "item") then
                deposited_any = true
            end
        end
    end
    
    if deposited_any then
        -- Play deposit sound
        local px, py = EntityGetTransform(ctx.my_player.entity)
        GamePlaySound("data/audio/Desktop/ui.bank", "ui/item_pick", px, py)
    end
end

-- Check for deposits at an arbitrary position (used by Holy Mountain statue)
-- deposit_pos: {x, y} - center position for deposit zone
-- zone_size: optional table with:
--   w: width of zone (default 150)
--   h: height of zone (default 50)
--   offset_x: x offset from center (default 0) - positive = zone shifted right
--   offset_y: y offset from center (default 0) - positive = zone shifted down
function base_storage.check_for_deposits_at_position(deposit_pos, zone_size)
    if not deposit_pos then return end
    
    local current_frame = GameGetFrameNum()
    if current_frame - last_deposit_check < DEPOSIT_CHECK_INTERVAL then
        return
    end
    last_deposit_check = current_frame
    
    -- Use same zone size as house interior by default
    local w = (zone_size and zone_size.w) or 150
    local h = (zone_size and zone_size.h) or 50
    local offset_x = (zone_size and zone_size.offset_x) or 0
    local offset_y = (zone_size and zone_size.offset_y) or 0
    
    -- Define deposit zone relative to deposit_pos
    -- With offset, the zone is shifted (e.g., offset_x=20 shifts zone 20px to the right)
    local half_w = w / 2
    local half_h = h / 2
    local deposit_zone = {
        x_min = -half_w + offset_x,
        x_max = half_w + offset_x,
        y_min = -half_h + offset_y,
        y_max = half_h + offset_y,
    }
    local deposit_zones = { deposit_zone }
    
    -- Find items that can be deposited
    local deposited_any = false
    
    -- Check for spell cards (card_action tag)
    local spells = EntityGetWithTag("card_action") or {}
    for _, spell_id in ipairs(spells) do
        if base_storage.try_deposit_item(spell_id, deposit_pos, deposit_zones, "spell") then
            deposited_any = true
        end
    end
    
    -- Check for wands
    local wands = EntityGetWithTag("wand") or {}
    for _, wand_id in ipairs(wands) do
        if base_storage.try_deposit_item(wand_id, deposit_pos, deposit_zones, "wand") then
            deposited_any = true
        end
    end
    
    -- Check for physics items (potions, etc)
    local items = EntityGetWithTag("item_physics") or {}
    for _, item_id in ipairs(items) do
        -- Skip wands (already handled)
        if not EntityHasTag(item_id, "wand") then
            if base_storage.try_deposit_item(item_id, deposit_pos, deposit_zones, "item") then
                deposited_any = true
            end
        end
    end
    
    if deposited_any then
        -- Play deposit sound
        local px, py = EntityGetTransform(ctx.my_player.entity)
        GamePlaySound("data/audio/Desktop/ui.bank", "ui/item_pick", px, py)
    end
end

function base_storage.try_deposit_item(entity_id, house_pos, zones, item_type)
    if not EntityGetIsAlive(entity_id) then
        return false
    end
    
    -- Skip items that were just withdrawn from storage (prevents re-eating)
    if EntityHasTag(entity_id, "survival_just_withdrawn") then
        -- Check if the protection timer has expired
        local timer_comp = EntityGetFirstComponentIncludingDisabled(entity_id, "VariableStorageComponent", "survival_withdraw_timer")
        if timer_comp then
            local expire_frame = ComponentGetValue2(timer_comp, "value_int")
            local current_frame = GameGetFrameNum()
            if current_frame >= expire_frame then
                -- Timer expired, remove the protection
                EntityRemoveTag(entity_id, "survival_just_withdrawn")
                EntityRemoveComponent(entity_id, timer_comp)
                print("[Survival] Protection expired for entity " .. tostring(entity_id))
                -- Continue to deposit check below
            else
                -- Still protected, skip this item
                if DEBUG_DEPOSITS then
                    print("[Survival] Item " .. tostring(entity_id) .. " still protected, " .. (expire_frame - current_frame) .. " frames left")
                end
                return false
            end
        else
            -- Has tag but no timer - still skip it for safety
            if DEBUG_DEPOSITS then
                print("[Survival] Item " .. tostring(entity_id) .. " has protection tag but no timer")
            end
            return false
        end
    end
    
    -- Check if item is "in world" (has physics, not in inventory)
    local in_world = false
    if item_type == "spell" then
        local physics = EntityGetComponent(entity_id, "SimplePhysicsComponent")
        in_world = physics ~= nil
    else
        local physics = EntityGetComponent(entity_id, "PhysicsBodyComponent")
        in_world = physics ~= nil
    end
    
    if not in_world then
        return false
    end
    
    -- Check if storage is full
    if #storage_state.items >= storage_state.max_items then
        -- Only show message once per item (tag it so we don't warn again)
        if not EntityHasTag(entity_id, "survival_storage_full_warned") then
            EntityAddTag(entity_id, "survival_storage_full_warned")
            GamePrint("Base storage is full! (36/36)")
        end
        return false
    end
    
    -- Get item position
    local ix, iy = EntityGetTransform(entity_id)
    if not ix or not iy then
        return false
    end
    
    -- Calculate position relative to house
    local rel_x = ix - house_pos.x
    local rel_y = iy - house_pos.y
    
    -- Debug: Log item position relative to house (only occasionally)
    if DEBUG_DEPOSITS then
        local current_frame = GameGetFrameNum()
        if current_frame - last_debug_frame < 5 then  -- Log right after the periodic debug
            print("[Survival] DEBUG: " .. item_type .. " at rel_pos " .. math.floor(rel_x) .. ", " .. math.floor(rel_y))
        end
    end
    
    -- Check if in any deposit zone
    local in_zone = false
    for _, zone in ipairs(zones) do
        if rel_x >= zone.x_min and rel_x <= zone.x_max and
           rel_y >= zone.y_min and rel_y <= zone.y_max then
            in_zone = true
            if DEBUG_DEPOSITS then
                print("[Survival] DEBUG: Item IN ZONE! Depositing...")
            end
            break
        end
    end
    
    if not in_zone then
        return false
    end
    
    -- Serialize the item
    local item_data = base_storage.serialize_item(entity_id, item_type)
    if not item_data then
        return false
    end
    
    -- Add to storage
    table.insert(storage_state.items, item_data)
    
    -- Show particle effect
    EntityLoad("data/entities/particles/poof_pink.xml", ix, iy)
    
    -- Destroy the entity
    EntityKill(entity_id)
    
    -- Get display name for feedback
    local display_name = get_friendly_name(item_data)
    GamePrint("Deposited: " .. display_name)
    
    print("[Survival] Deposited: " .. display_name)
    
    -- Sync to other players (include display name for their message)
    rpc.item_deposited(item_data, display_name)
    
    -- Host saves to persistence
    if ctx.is_host then
        save_storage_to_globals()
    end
    
    return true
end

-- Map entity tags to their XML file paths
-- This is needed because EntityGetFilename returns the wrong value for inventory items
local ITEM_TAG_TO_FILE = {
    potion = "data/entities/items/pickup/potion.xml",
    potion_secret = "data/entities/items/pickup/potion_secret.xml",
    powder_stash = "data/entities/items/pickup/powder_stash.xml",
    tablet = "data/entities/items/pickup/tablet.xml",
    runestone = "data/entities/items/pickup/runestone.xml",
    broken_wand = "data/entities/items/pickup/broken_wand.xml",
    key = "data/entities/items/pickup/key.xml",
    orb = "data/entities/items/pickup/orb.xml",
    -- Add more as needed
}

function base_storage.get_item_filename(entity_id)
    -- First, try to identify by tags (most reliable for inventory items)
    for tag, filepath in pairs(ITEM_TAG_TO_FILE) do
        if EntityHasTag(entity_id, tag) then
            return filepath
        end
    end
    
    -- Fallback: try EntityGetFilename but validate it's not the player
    local filename = EntityGetFilename(entity_id)
    if filename and filename ~= "" and not string.find(filename, "player.xml") then
        return filename
    end
    
    -- Last resort: check for specific components to guess the type
    -- MaterialInventoryComponent usually means it's a potion-like container
    local mat_inv = EntityGetFirstComponentIncludingDisabled(entity_id, "MaterialInventoryComponent")
    if mat_inv then
        return "data/entities/items/pickup/potion.xml"
    end
    
    return nil
end

function base_storage.serialize_item(entity_id, item_type)
    local item_data = {
        item_type = item_type,
        action_id = "",
        ui_sprite = "",
        item_name = "",
        filename = "",
        material = "",  -- For potions/powder stashes
        material_amount = 0,
    }
    
    if item_type == "spell" then
        -- Get action_id from ItemActionComponent
        local action_comp = EntityGetFirstComponentIncludingDisabled(entity_id, "ItemActionComponent")
        if action_comp then
            item_data.action_id = ComponentGetValue2(action_comp, "action_id") or ""
        end
        
        -- Get item info
        local item_comp = EntityGetFirstComponentIncludingDisabled(entity_id, "ItemComponent")
        if item_comp then
            item_data.ui_sprite = ComponentGetValue2(item_comp, "ui_sprite") or ""
            item_data.item_name = ComponentGetValue2(item_comp, "item_name") or ""
        end
        
        -- Build icon path if needed
        if item_data.ui_sprite == "" and item_data.action_id ~= "" then
            item_data.ui_sprite = "data/ui_gfx/gun_actions/" .. string.lower(item_data.action_id) .. ".png"
        end
        
    elseif item_type == "wand" then
        -- For wands, we store the filename to reload them
        item_data.filename = base_storage.get_item_filename(entity_id) or ""
        
        local item_comp = EntityGetFirstComponentIncludingDisabled(entity_id, "ItemComponent")
        if item_comp then
            item_data.ui_sprite = ComponentGetValue2(item_comp, "ui_sprite") or ""
            item_data.item_name = ComponentGetValue2(item_comp, "item_name") or ""
        end
        
        -- For wands, try to get sprite from AbilityComponent
        if item_data.ui_sprite == "" then
            local ability_comp = EntityGetFirstComponentIncludingDisabled(entity_id, "AbilityComponent")
            if ability_comp then
                item_data.ui_sprite = ComponentGetValue2(ability_comp, "sprite_file") or ""
            end
        end
        
        -- TODO: Full wand serialization (stats, spells) for complete wand storage
        -- For now, we just store basic info
        
    else
        -- Generic item - use our safe filename getter
        item_data.filename = base_storage.get_item_filename(entity_id) or ""
        
        local item_comp = EntityGetFirstComponentIncludingDisabled(entity_id, "ItemComponent")
        if item_comp then
            item_data.ui_sprite = ComponentGetValue2(item_comp, "ui_sprite") or ""
            item_data.item_name = ComponentGetValue2(item_comp, "item_name") or ""
        end
        
        -- For potions/powder stashes, save the material contents
        if EntityHasTag(entity_id, "potion") or EntityHasTag(entity_id, "powder_stash") then
            local material = GetMaterialInventoryMainMaterial(entity_id)
            if material and material ~= 0 then
                item_data.material = CellFactory_GetName(material)
                -- Get the amount of material
                local mat_inv = EntityGetFirstComponentIncludingDisabled(entity_id, "MaterialInventoryComponent")
                if mat_inv then
                    -- Get count_per_material_type to find the amount
                    local count = ComponentGetValue2(mat_inv, "count_per_material_type")
                    if count and material < #count then
                        item_data.material_amount = count[material + 1] or 1000  -- +1 for Lua 1-indexing
                    else
                        item_data.material_amount = 1000  -- Default
                    end
                end
                -- Update the display name to include material
                local mat_name = GameTextGetTranslatedOrNot("$mat_" .. item_data.material)
                if mat_name and mat_name ~= "" then
                    item_data.item_name = mat_name
                end
                -- Build a better UI sprite path for the material if possible
                item_data.ui_sprite = "data/ui_gfx/items/potion.png"  -- Default potion icon
            end
        end
    end
    
    -- Validate - need at least action_id or filename
    if item_data.action_id == "" and item_data.filename == "" then
        print("[Survival] serialize_item: Failed to get filename for entity " .. tostring(entity_id))
        return nil
    end
    
    -- Debug logging removed for cleaner output
    
    return item_data
end

-- ============================================================================
-- WITHDRAW SYSTEM
-- ============================================================================

function base_storage.take_item(slot_index)
    if slot_index < 1 or slot_index > #storage_state.items then
        return false
    end
    
    local item_data = storage_state.items[slot_index]
    if not item_data then
        return false
    end
    
    local player_entity = ctx.my_player.entity
    local x, y = EntityGetTransform(player_entity)
    
    -- Find the appropriate inventory
    local children = EntityGetAllChildren(player_entity) or {}
    local inventory_quick = nil
    local inventory_full = nil
    
    for _, child in ipairs(children) do
        local name = EntityGetName(child)
        if name == "inventory_quick" then
            inventory_quick = child
        elseif name == "inventory_full" then
            inventory_full = child
        end
    end
    
    -- Verbose logging removed
    
    -- For items (potions, wands, etc), add directly to inventory_quick
    if item_data.item_type == "item" or item_data.item_type == "wand" then
        if not inventory_quick then
            GamePrint("Error: No item inventory found!")
            return false
        end
        
        -- Check for empty slot first
        local empty_slot = base_storage.find_empty_quick_slot(player_entity)
        if not empty_slot then
            GamePrint("Inventory full!")
            return false
        end
        
        -- Verbose logging removed
        
        -- For potions, use potion_empty.xml as base and fill with the correct material
        local filename_to_load = item_data.filename
        if item_data.material and item_data.material ~= "" then
            -- Use empty potion as base so it doesn't randomize the contents
            filename_to_load = "data/entities/items/pickup/potion_empty.xml"
        end
        
        -- Validate filename before loading
        if not filename_to_load or filename_to_load == "" then
            print("[Survival] take_item: ERROR - No valid filename to load!")
            GamePrint("Error: Invalid item data!")
            return false
        end
        
        -- Spawn temporarily at player position
        local spawned_entity = EntityLoad(filename_to_load, x, y)
        if not spawned_entity or spawned_entity == 0 then
            GamePrint("Error: Failed to spawn item!")
            return false
        end
        
        -- Verbose logging removed
        
        -- If this is a potion with material, restore the material
        if item_data.material and item_data.material ~= "" then
            local amount = item_data.material_amount or 1000
            AddMaterialInventoryMaterial(spawned_entity, item_data.material, amount)
            -- Verbose logging removed
        end
        
        -- Tell EW's sync system to NOT track this entity
        ewext.notrack(spawned_entity)
        
        -- Add to inventory
        EntityAddChild(inventory_quick, spawned_entity)
        
        -- Set the inventory slot
        local item_comp = EntityGetFirstComponentIncludingDisabled(spawned_entity, "ItemComponent")
        if item_comp then
            ComponentSetValue2(item_comp, "inventory_slot", empty_slot, 0)
            ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
        end
        
        -- Disable world components, enable inventory components
        EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_world", false)
        EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_hand", false)
        EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_inventory", true)
        
        -- Disable SpriteParticleEmitterComponent (potions have spark effects that shouldn't show in inventory)
        local particle_emitters = EntityGetComponentIncludingDisabled(spawned_entity, "SpriteParticleEmitterComponent") or {}
        for _, emitter in ipairs(particle_emitters) do
            EntitySetComponentIsEnabled(spawned_entity, emitter, false)
        end
        
        -- Special handling for Kammi items - they need to be tracked for base relocation
        if filename_to_load and string.find(filename_to_load, "safe_haven") then
            -- Tag it as a survival Kammi for relocation
            EntityAddTag(spawned_entity, "survival_kammi")
            EntityAddTag(spawned_entity, "survival_kammi_relocation")
            
            -- Tell kammi_house to track this entity
            if kammi_house and kammi_house.track_kammi then
                kammi_house.track_kammi(spawned_entity, true)  -- true = is relocation
                print("[Survival] Withdrawn Kammi tracked for relocation: " .. tostring(spawned_entity))
            end
        end
        
        -- Get display name before removing
        local display_name = get_friendly_name(item_data)
        
        -- Remove from storage and sync (include display name for other players)
        table.remove(storage_state.items, slot_index)
        rpc.item_withdrawn(slot_index, display_name)
        
        -- Host saves to persistence
        if ctx.is_host then
            save_storage_to_globals()
        end
        
        GamePrint("Withdrew: " .. display_name)
        return true
    end
    
    -- For spells, add to inventory_full
    if item_data.item_type == "spell" and item_data.action_id ~= "" then
        if not inventory_full then
            GamePrint("Error: No spell inventory found!")
            return false
        end
        
        -- Check for empty slot BEFORE spawning the entity
        local empty_slot = base_storage.find_empty_spell_slot(player_entity)
        if not empty_slot then
            GamePrint("Spell inventory full!")
            return false
        end
        
        local spawned_entity = CreateItemActionEntity(item_data.action_id, x, y)
        if not spawned_entity or spawned_entity == 0 then
            GamePrint("Error: Failed to spawn spell!")
            return false
        end
        
        -- Tell EW's sync system to NOT track this entity
        ewext.notrack(spawned_entity)
        
        EntityAddChild(inventory_full, spawned_entity)
        
        local item_comp = EntityGetFirstComponentIncludingDisabled(spawned_entity, "ItemComponent")
        if item_comp then
            ComponentSetValue2(item_comp, "inventory_slot", empty_slot.x, empty_slot.y)
            ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
        end
        
        EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_world", false)
        EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_hand", false)
        EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_inventory", true)
        
        -- Get display name before removing
        local display_name = get_friendly_name(item_data)
        
        -- Remove from storage and sync (include display name for other players)
        table.remove(storage_state.items, slot_index)
        rpc.item_withdrawn(slot_index, display_name)
        
        -- Host saves to persistence
        if ctx.is_host then
            save_storage_to_globals()
        end
        
        GamePrint("Withdrew: " .. display_name)
        return true
    end
    
    return false
end

function base_storage.take_all()
    local count = 0
    local total = #storage_state.items
    
    for i = 1, total do
        if #storage_state.items > 0 then
            if base_storage.take_item(1) then
                count = count + 1
            else
                break
            end
        end
    end
    
    if count > 0 then
        GamePrint("Withdrew " .. count .. " items!")
    end
end

-- These functions now delegate to the centralized inventory_util module
function base_storage.find_empty_spell_slot(player_entity)
    return inventory_util.find_empty_spell_slot(player_entity)
end

function base_storage.find_empty_quick_slot(player_entity)
    return inventory_util.find_empty_item_slot(player_entity)
end

-- ============================================================================
-- UI SYSTEM
-- ============================================================================

function base_storage.open()
    if ui_open then
        return
    end

    -- Verbose logging removed
    ui_open = true

    if not gui then
        gui = GuiCreate()
    end
end

function base_storage.close()
    -- Verbose logging removed
    ui_open = false
end

function base_storage.is_open()
    return ui_open
end

function base_storage.render_ui()
    if not ui_open or not gui then
        return
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Get upgrade grid size from base_upgrades module
    local UPGRADE_COLS, UPGRADE_ROWS = 2, 2  -- Default
    if base_upgrades then
        UPGRADE_COLS, UPGRADE_ROWS = base_upgrades.get_grid_size()
    end
    
    -- Calculate panel size (wider to accommodate upgrades section)
    local inventory_grid_w = GRID_COLS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local inventory_grid_h = GRID_ROWS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local upgrade_grid_w = UPGRADE_COLS * (SLOT_SIZE + UPGRADE_SLOT_PADDING) + UPGRADE_SLOT_PADDING
    local upgrade_grid_h = UPGRADE_ROWS * (SLOT_SIZE + UPGRADE_SLOT_PADDING) + UPGRADE_SLOT_PADDING
    local section_gap = 15  -- Gap between inventory and upgrades
    local header_h = 20
    local label_h = 15  -- Height for section labels
    local footer_h = 25
    local panel_w = inventory_grid_w + section_gap + upgrade_grid_w + 30
    local panel_h = header_h + label_h + inventory_grid_h + footer_h + 10
    
    -- Position the panel - if dropped_backpack UI is also open, position on LEFT side
    local panel_x
    local panel_y = (screen_h - panel_h) / 2
    local side_by_side_gap = 10
    
    if dropped_backpack_module and dropped_backpack_module.is_open() then
        -- Position on LEFT side of screen center
        panel_x = (screen_w / 2) - panel_w - side_by_side_gap
    else
        -- Center the panel normally
        panel_x = (screen_w - panel_w) / 2
    end
    
    -- Background panel
    GuiZSetForNextWidget(gui, 20)
    GuiImageNinePiece(gui, 3000, panel_x, panel_y, panel_w, panel_h, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Close button [X] in top right
    GuiZSetForNextWidget(gui, -101)
    if GuiButton(gui, 3001, panel_x + panel_w - 20, panel_y + 5, "[X]") then
        base_storage.close()
        return
    end
    
    -- Initialize spell lookup
    init_spell_lookup()
    
    -- ========================================
    -- INVENTORY SECTION (Left side)
    -- ========================================
    local inv_x = panel_x + 10
    local inv_label_y = panel_y + header_h
    local inv_grid_y = inv_label_y + label_h
    
    -- "Inventory" label
    local item_count = #storage_state.items
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, inv_x, inv_label_y, "Inventory (" .. item_count .. "/" .. storage_state.max_items .. ")")
    
    -- Render 6x6 inventory grid
    local slot_index = 1
    local hovered_item = nil
    local hovered_upgrade = nil
    
    for row = 0, GRID_ROWS - 1 do
        for col = 0, GRID_COLS - 1 do
            local sx = inv_x + col * (SLOT_SIZE + SLOT_PADDING)
            local sy = inv_grid_y + row * (SLOT_SIZE + SLOT_PADDING)
            
            local widget_id = 4000 + row * GRID_COLS + col
            
            if slot_index <= #storage_state.items then
                local item = storage_state.items[slot_index]
                local current_slot = slot_index  -- Capture for click handler
                
                -- Get icon
                local icon_path = "data/ui_gfx/gun_actions/unidentified.png"
                if item.item_type == "spell" and item.action_id ~= "" then
                    local lookup = spell_lookup[item.action_id]
                    if lookup and lookup.icon then
                        icon_path = lookup.icon
                    end
                elseif item.ui_sprite and item.ui_sprite ~= "" then
                    icon_path = item.ui_sprite
                end
                
                -- Clickable slot
                local clicked = GuiImageButton(gui, widget_id, sx, sy, "", "data/ui_gfx/inventory/inventory_box.png")
                local _, _, hovered, bx, by, bw, bh = GuiGetPreviousWidgetInfo(gui)
                
                -- Center icon
                local icon_w, icon_h = GuiGetImageDimensions(gui, icon_path, 1)
                local icon_x = bx + (bw / 2) - (icon_w / 2)
                local icon_y = by + (bh / 2) - (icon_h / 2)
                
                -- Show icon
                GuiZSetForNextWidget(gui, -10)
                GuiImage(gui, widget_id + 500, icon_x, icon_y, icon_path, 1, 1, 1)
                
                if clicked then
                    -- Take item without closing UI (allows taking multiple items)
                    base_storage.take_item(current_slot)
                    return  -- Return to refresh UI on next frame
                end
                
                -- Track hovered item for tooltip
                if hovered and item then
                    hovered_item = item
                end
            else
                -- Empty slot
                GuiImage(gui, widget_id, sx, sy, "data/ui_gfx/inventory/inventory_box.png", 1, 1, 1)
            end
            
            slot_index = slot_index + 1
        end
    end
    
    -- ========================================
    -- UPGRADES SECTION (Right side)
    -- Shows only upgrades that are NOT yet chosen
    -- Hidden when all upgrades have been chosen
    -- ========================================
    local upgrade_x = inv_x + inventory_grid_w + section_gap
    local upgrade_label_y = panel_y + header_h
    local upgrade_grid_y = upgrade_label_y + label_h

    local upgrades_section_rendered = false
    local explainer_y = 0  -- Initialize explainer_y

    -- Track if upgrade is locked for tooltip display
    local hovered_upgrade_locked = false
    local hovered_upgrade_locked_reason = nil

    -- First, collect upgrades that should be shown (not yet chosen)
    local UPGRADES = base_upgrades and base_upgrades.get_upgrades() or {}
    local upgrades_to_show = {}
    local chosen_upgrades = {}  -- For the Upgrade Store section

    for i, upgrade in ipairs(UPGRADES) do
        local tier = upgrade.tier or i
        local has_chosen = upgrade_rewards and upgrade_rewards.has_chosen(tier) or false

        if has_chosen then
            -- This upgrade was chosen - only spells go to Upgrade Store for rebuying
            local chosen = upgrade_rewards.get_chosen(tier)
            if chosen and chosen.type == "spell" then
                table.insert(chosen_upgrades, {
                    upgrade = upgrade,
                    tier = tier,
                    chosen = chosen
                })
            end
            -- Perks are hidden after being chosen (not added to any section)
        else
            -- Not chosen yet - show in Upgrades section
            table.insert(upgrades_to_show, {
                upgrade = upgrade,
                tier = tier
            })
        end
    end

    -- Only render upgrades section if there are upgrades to show
    if #upgrades_to_show > 0 then
        upgrades_section_rendered = true

        -- "Upgrades" label
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, upgrade_x, upgrade_label_y, "Upgrades")

        -- Render upgrades that are NOT yet chosen
        local displayed_upgrade_count = 0
        for col, upgrade_data in ipairs(upgrades_to_show) do
        local sx = upgrade_x + (col - 1) * (SLOT_SIZE + UPGRADE_SLOT_PADDING)
        local sy = upgrade_grid_y
        
        local widget_id = 5000 + col
        local upgrade = upgrade_data.upgrade
        local tier = upgrade_data.tier
        
        -- Check if upgrade is unlocked
        local is_unlocked = base_upgrades and base_upgrades.is_upgrade_unlocked(upgrade) or false
        
        if is_unlocked then
            -- UNLOCKED but not yet chosen: Click to open selection
            local clicked = GuiImageButton(gui, widget_id, sx, sy, "", "data/ui_gfx/inventory/inventory_box.png")
            local _, _, hovered, bx, by, bw, bh = GuiGetPreviousWidgetInfo(gui)
            
            -- Show upgrade icon
            local icon_path = upgrade.icon or "data/ui_gfx/gun_actions/unidentified.png"
            local icon_w, icon_h = GuiGetImageDimensions(gui, icon_path, 1)
            local icon_x = bx + (bw / 2) - (icon_w / 2)
            local icon_y = by + (bh / 2) - (icon_h / 2)
            
            GuiZSetForNextWidget(gui, -10)
            GuiImage(gui, widget_id + 500, icon_x, icon_y, icon_path, 1, 1, 1)
            
            if clicked then
                -- Open selection UI for first-time choice
                if upgrade_rewards then
                    base_storage.close()
                    upgrade_rewards.open_selection(tier)
                end
                return
            end
            
            -- Track hovered upgrade for tooltip
            if hovered then
                hovered_upgrade = upgrade
                hovered_upgrade_locked = false
                hovered_upgrade.chosen = nil
            end
        else
            -- LOCKED: Greyed out slot
            GuiColorSetForNextWidget(gui, 0.5, 0.5, 0.5, 0.7)
            GuiImage(gui, widget_id, sx, sy, "data/ui_gfx/inventory/inventory_box.png", 0.5, 1, 1)
            local _, _, hovered, bx, by, bw, bh = GuiGetPreviousWidgetInfo(gui)
            
            -- Show upgrade icon (dimmed)
            local icon_path = upgrade.icon or "data/ui_gfx/gun_actions/unidentified.png"
            local icon_w, icon_h = GuiGetImageDimensions(gui, icon_path, 1)
            local icon_x = bx + (bw / 2) - (icon_w / 2)
            local icon_y = by + (bh / 2) - (icon_h / 2)
            
            GuiZSetForNextWidget(gui, -10)
            GuiColorSetForNextWidget(gui, 0.4, 0.4, 0.4, 0.6)
            GuiImage(gui, widget_id + 500, icon_x, icon_y, icon_path, 0.5, 1, 1)
            
            -- Track hovered locked upgrade for tooltip
            if hovered then
                hovered_upgrade = upgrade
                hovered_upgrade_locked = true
                hovered_upgrade_locked_reason = "Reach deeper to unlock"
            end
        end
        
            displayed_upgrade_count = displayed_upgrade_count + 1
        end

        -- Explainer text below upgrade grid (right side) - only if upgrades section rendered
        explainer_y = upgrade_grid_y + upgrade_grid_h + 3
        GuiColorSetForNextWidget(gui, 0.6, 0.6, 0.6, 1)
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, upgrade_x, explainer_y, "Reach deeper to unlock upgrades.")
    else
        -- No upgrades section rendered, start upgrade store at header position
        explainer_y = upgrade_label_y
    end

    -- Explainer text below inventory grid (left side)
    local inv_explainer_y = inv_grid_y + inventory_grid_h + 3
    GuiColorSetForNextWidget(gui, 0.6, 0.6, 0.6, 1)
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, inv_x, inv_explainer_y, "Drop Items to Store")

    -- Track current Y position for sections below
    local current_section_y = explainer_y + 15
    
    -- ========================================
    -- UPGRADE STORE SECTION (items player has chosen - rebuy for 100g)
    -- Only shown if player has made at least one choice
    -- ========================================
    if #chosen_upgrades > 0 then
        local store_label_y = current_section_y
        local store_grid_y = store_label_y + label_h
        
        -- "Upgrade Store" label
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, upgrade_x, store_label_y, "Upgrade Store")
        
        -- Render chosen upgrades in a row
        for col, chosen_data in ipairs(chosen_upgrades) do
            local sx = upgrade_x + (col - 1) * (SLOT_SIZE + UPGRADE_SLOT_PADDING)
            local sy = store_grid_y
            
            local widget_id = 5500 + col
            local tier = chosen_data.tier
            local chosen = chosen_data.chosen
            
            -- Clickable slot for rebuy
            local clicked = GuiImageButton(gui, widget_id, sx, sy, "", "data/ui_gfx/inventory/inventory_box.png")
            local _, _, hovered, bx, by, bw, bh = GuiGetPreviousWidgetInfo(gui)
            
            -- Show the chosen item's icon
            local icon_path = "data/ui_gfx/gun_actions/unidentified.png"
            if chosen and chosen.type == "spell" then
                init_spell_lookup()
                local info = spell_lookup[chosen.id]
                if info and info.icon then
                    icon_path = info.icon
                end
            end
            
            local icon_w, icon_h = GuiGetImageDimensions(gui, icon_path, 1)
            local icon_x = bx + (bw / 2) - (icon_w / 2)
            local icon_y = by + (bh / 2) - (icon_h / 2)
            
            GuiZSetForNextWidget(gui, -10)
            GuiImage(gui, widget_id + 500, icon_x, icon_y, icon_path, 1, 1, 1)
            
            if clicked then
                -- Rebuy the chosen reward for 100g
                if upgrade_rewards then
                    upgrade_rewards.rebuy(tier)
                end
            end
            
            -- Track hovered for tooltip
            if hovered then
                -- Create a fake upgrade object for tooltip
                hovered_upgrade = {
                    name = chosen.id,
                    description = "Rebuy your chosen reward",
                    chosen = chosen
                }
                hovered_upgrade_locked = false
            end
        end
        
        -- Update current Y for next section
        current_section_y = store_grid_y + SLOT_SIZE + 10
    end
    
    -- ========================================
    -- RELOCATE SECTION (1x1 Kammi - always unlocked)
    -- ========================================
    local relocate_label_y = current_section_y
    local relocate_grid_y = relocate_label_y + label_h
    
    -- "Relocate" label
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, upgrade_x, relocate_label_y, "Relocate")
    
    -- Render 1x1 relocate slot
    local relocate_upgrade = base_upgrades and base_upgrades.get_relocate_upgrade() or nil
    if relocate_upgrade then
        local sx = upgrade_x
        local sy = relocate_grid_y
        local widget_id = 6000
        
        -- Clickable slot (same style as inventory)
        local clicked = GuiImageButton(gui, widget_id, sx, sy, "", "data/ui_gfx/inventory/inventory_box.png")
        local _, _, hovered, bx, by, bw, bh = GuiGetPreviousWidgetInfo(gui)
        
        -- Upgrade icon (centered)
        local icon_path = relocate_upgrade.icon or "data/ui_gfx/items/safe_haven.png"
        local icon_w, icon_h = GuiGetImageDimensions(gui, icon_path, 1)
        local icon_x = bx + (bw / 2) - (icon_w / 2)
        local icon_y = by + (bh / 2) - (icon_h / 2)
        
        GuiZSetForNextWidget(gui, -10)
        GuiImage(gui, widget_id + 500, icon_x, icon_y, icon_path, 1, 1, 1)
        
        if hovered then
            hovered_upgrade = relocate_upgrade
            hovered_upgrade_locked = false
        end
        
        if clicked then
            -- Try to purchase the relocate upgrade
            local player_entity = ctx.my_player.entity
            local wallet = player_entity and EntityGetFirstComponentIncludingDisabled(player_entity, "WalletComponent")
            local gold = wallet and ComponentGetValue2(wallet, "money") or 0
            
            if gold >= relocate_upgrade.cost then
                -- Deduct gold and execute
                ComponentSetValue2(wallet, "money", gold - relocate_upgrade.cost)
                GamePrint("Purchased: " .. relocate_upgrade.name)
                if base_upgrades then
                    base_upgrades.execute_upgrade(relocate_upgrade.id)
                end
            else
                GamePrint("Not enough gold! Need " .. relocate_upgrade.cost .. "g")
            end
        end
    end
    
    -- ========================================
    -- TOOLTIPS
    -- ========================================
        -- Position tooltip to the LEFT of the panel (panel is wide with 1x6 grid)
        local tooltip_x = panel_x - 120
        local tooltip_y = panel_y
        
    -- Helper function for text with gray color (like the game's tooltips)
        local function gui_text_shadow(x, y, text, z)
            z = z or -201
            GuiColorSetForNextWidget(gui, 0.8, 0.8, 0.8, 1)
            GuiZSetForNextWidget(gui, z)
            GuiText(gui, x, y, text)
        end
        
    -- Render tooltip for hovered upgrade
    if hovered_upgrade then
        GuiBeginAutoBox(gui)
        GuiLayoutBeginHorizontal(gui, tooltip_x, tooltip_y, true)
        GuiLayoutBeginVertical(gui, 0, 0)
        
        -- Check if already chosen for this tier
        local has_chosen = hovered_upgrade.chosen ~= nil
        
        -- Upgrade name (uppercase) - grey if locked
        if hovered_upgrade_locked then
            GuiColorSetForNextWidget(gui, 0.5, 0.5, 0.5, 1)
        else
            GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
        end
        GuiZSetForNextWidget(gui, -201)
        
        -- Show different name if already chosen
        if has_chosen then
            -- Show the chosen item name
            local chosen_name = hovered_upgrade.chosen.id
            if hovered_upgrade.chosen.type == "spell" then
                init_spell_lookup()
                local info = spell_lookup[hovered_upgrade.chosen.id]
                if info and info.name then
                    chosen_name = GameTextGetTranslatedOrNot(info.name)
                end
            end
            GuiText(gui, 0, 0, chosen_name:upper())
        else
            GuiText(gui, 0, 0, hovered_upgrade.name:upper())
        end
        
        -- Description
        local desc_to_show = hovered_upgrade.description
        if has_chosen and hovered_upgrade.chosen.type == "spell" then
            init_spell_lookup()
            local info = spell_lookup[hovered_upgrade.chosen.id]
            if info and info.description then
                desc_to_show = GameTextGetTranslatedOrNot(info.description)
            end
        end
        
        if desc_to_show and desc_to_show ~= "" then
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, -4, " ")
            if hovered_upgrade_locked then
                GuiColorSetForNextWidget(gui, 0.4, 0.4, 0.4, 1)
            else
                GuiColorSetForNextWidget(gui, 0.7, 0.7, 0.7, 1)
            end
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, 0, desc_to_show)
        end
        
        -- Cost or Locked status
        GuiZSetForNextWidget(gui, -201)
        GuiText(gui, 0, -4, " ")
        if hovered_upgrade_locked then
            -- Show locked message in red/orange
            GuiColorSetForNextWidget(gui, 0.8, 0.4, 0.2, 1)
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, 0, hovered_upgrade_locked_reason or "Reach deeper to unlock")
        elseif hovered_upgrade.id == "relocate_kammi" then
            -- Show purchase cost for relocate upgrade
            gui_text_shadow(0, 0, "Cost: 350g")
        elseif has_chosen then
            -- Show rebuy cost
            gui_text_shadow(0, 0, "Rebuy: 100g")
        else
            -- Show "Click to choose"
            GuiColorSetForNextWidget(gui, 0.5, 1, 0.5, 1)
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, 0, "Click to choose reward")
        end

        -- Click action hint (only if unlocked)
        if not hovered_upgrade_locked then
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, -4, " ")
            GuiColorSetForNextWidget(gui, 0.6, 0.6, 0.6, 1)
            GuiZSetForNextWidget(gui, -201)
            if hovered_upgrade.id == "relocate_kammi" then
                GuiText(gui, 0, 0, "Click to purchase")
            elseif has_chosen then
                GuiText(gui, 0, 0, "Click to rebuy")
            else
                GuiText(gui, 0, 0, "Choose 1 of 3 options")
            end
        end
        
        GuiLayoutEnd(gui)
        GuiLayoutEnd(gui)
        GuiZSetForNextWidget(gui, -200)
        GuiEndAutoBoxNinePiece(gui)
        
    -- Render tooltip for hovered inventory item
    elseif hovered_item then
        GuiBeginAutoBox(gui)
        GuiLayoutBeginHorizontal(gui, tooltip_x, tooltip_y, true)
        GuiLayoutBeginVertical(gui, 0, 0)
        
        if hovered_item.item_type == "spell" and hovered_item.action_id ~= "" then
            -- Spell tooltip - basic info
            local lookup = spell_lookup[hovered_item.action_id]
            if lookup then
                -- Spell name (uppercase)
                local spell_name = GameTextGetTranslatedOrNot(lookup.name or hovered_item.action_id)
                GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
                GuiZSetForNextWidget(gui, -201)
                GuiText(gui, 0, 0, spell_name:upper())
                
                -- Description
                local desc = GameTextGetTranslatedOrNot(lookup.description or "")
                if desc and desc ~= "" then
                    GuiZSetForNextWidget(gui, -201)
                    GuiText(gui, 0, -4, " ")
                    GuiColorSetForNextWidget(gui, 0.7, 0.7, 0.7, 1)
                    GuiZSetForNextWidget(gui, -201)
                    GuiText(gui, 0, 0, desc)
                end
                
                -- Spacer
                GuiZSetForNextWidget(gui, -201)
                GuiText(gui, 0, -4, " ")
                
                -- Type
                local type_name = ACTION_TYPE_NAMES[lookup.type] or "$inventory_actiontype_other"
                type_name = GameTextGetTranslatedOrNot(type_name)
                gui_text_shadow(0, 0, GameTextGetTranslatedOrNot("$inventory_actiontype") .. ": " .. type_name)
                
                -- Mana
                gui_text_shadow(0, 0, GameTextGetTranslatedOrNot("$inventory_manadrain") .. ": " .. tostring(lookup.mana))
                
                -- Uses remaining (if limited)
                if lookup.max_uses and lookup.max_uses > 0 then
                    gui_text_shadow(0, 0, GameTextGetTranslatedOrNot("$inventory_usesremaining") .. ": " .. tostring(lookup.max_uses))
                end
            else
                -- Fallback for unknown spell
                GuiZSetForNextWidget(gui, -201)
                GuiText(gui, 0, 0, hovered_item.action_id:upper())
            end
            
        elseif hovered_item.material and hovered_item.material ~= "" then
            -- Potion tooltip
            local mat_name = GameTextGetTranslatedOrNot("$mat_" .. hovered_item.material)
            if not mat_name or mat_name == "" or mat_name == "$mat_" .. hovered_item.material then
                mat_name = hovered_item.material
            end
            
            local display_name = GameTextGet("$item_potion_with_material", mat_name)
            if not display_name or display_name == "" then
                display_name = "Flask of " .. mat_name
            end
            
            -- Add fill percentage
            if hovered_item.material_amount and hovered_item.material_amount > 0 then
                local fill_percent = math.ceil((hovered_item.material_amount / 1000) * 100)
                display_name = display_name:upper() .. " (" .. fill_percent .. "%)"
            else
                display_name = display_name:upper()
            end
            
            GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, 0, display_name)
            
            -- Description
            local desc = GameTextGetTranslatedOrNot("$item_description_potion")
            if desc and desc ~= "" then
                GuiZSetForNextWidget(gui, -201)
                GuiText(gui, 0, -4, " ")
                GuiColorSetForNextWidget(gui, 0.7, 0.7, 0.7, 1)
                GuiZSetForNextWidget(gui, -201)
                GuiText(gui, 0, 0, desc)
            end
            
            -- Material amount
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, -4, " ")
            gui_text_shadow(0, 0, mat_name .. ": " .. tostring(hovered_item.material_amount or 1000))
            
        else
            -- Generic item tooltip
            local display_name = hovered_item.item_name or "Item"
            if display_name:sub(1,1) == "$" then
                display_name = GameTextGetTranslatedOrNot(display_name)
            end
            
            GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, 0, display_name:upper())
        end
        
        -- Footer: Click to withdraw
        GuiZSetForNextWidget(gui, -201)
        GuiText(gui, 0, -4, " ")
        GuiColorSetForNextWidget(gui, 0.6, 0.6, 0.6, 1)
        GuiZSetForNextWidget(gui, -201)
        GuiText(gui, 0, 0, "Click to withdraw")
        
        GuiLayoutEnd(gui)
        GuiLayoutEnd(gui)
        GuiZSetForNextWidget(gui, -200)
        GuiEndAutoBoxNinePiece(gui)
    end
    
    -- Footer
    local footer_y = inv_grid_y + inventory_grid_h + 5
    
    -- Close on Escape
    if InputIsKeyJustDown(41) then
        base_storage.close()
    end
end

-- ============================================================================
-- RPC FUNCTIONS
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.item_deposited(item_data, display_name)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player deposited an item
        if #storage_state.items < storage_state.max_items then
            table.insert(storage_state.items, item_data)
            
            -- Show message with player name and item name
            local player_data = ctx.players[ctx.rpc_peer_id]
            local player_name = player_data and player_data.name or "Player"
            GamePrint(player_name .. " deposited: " .. (display_name or "Item"))
            
            -- Host saves to persistence
            if ctx.is_host then
                save_storage_to_globals()
            end
        end
    end
end

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.item_withdrawn(slot_index, display_name)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player withdrew an item
        if slot_index >= 1 and slot_index <= #storage_state.items then
            table.remove(storage_state.items, slot_index)
            
            -- Show message with player name and item name
            local player_data = ctx.players[ctx.rpc_peer_id]
            local player_name = player_data and player_data.name or "Player"
            GamePrint(player_name .. " withdrew: " .. (display_name or "Item"))
            
            -- Host saves to persistence
            if ctx.is_host then
                save_storage_to_globals()
            end
        end
    end
end

-- Full storage sync (used on join and after starter spell generation)
rpc.opts_reliable()
function rpc.sync_full_storage(items_data)
    -- Accept sync from host
    if ctx.rpc_peer_id == ctx.host_id then
        storage_state.items = items_data or {}
        print("[Survival] Base storage synced from host: " .. #storage_state.items .. " items")
    end
end

-- Request sync from host (called by non-host players on join)
rpc.opts_reliable()
function rpc.request_storage_sync()
    -- Only host responds to sync requests
    if ctx.is_host then
        print("[Survival] Storage sync requested by peer " .. tostring(ctx.rpc_peer_id))
        rpc.sync_full_storage(storage_state.items)
    end
end

-- ============================================================================
-- CROSS-CALL REGISTRATION
-- ============================================================================

util.add_cross_call("survival_open_base_storage", base_storage.open)
util.add_cross_call("survival_close_base_storage", base_storage.close)
util.add_cross_call("survival_is_base_storage_open", base_storage.is_open)

return base_storage

