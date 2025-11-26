-- Dropped Backpack System for Survival Mode
-- Creates a dropped backpack entity on death containing the player's spells
-- Players can interact with dropped backpacks to retrieve spells via a 6x6 inventory UI
-- 
-- Spell data is serialized as a simple delimited string (action_id|icon;...)
-- This is more reliable than bitser for simple data and avoids deserialization errors
--
-- PERSISTENCE & SYNC:
-- - Backpacks are tracked by a global ID (GID) = peer_id + "_" + frame_num
-- - Host persists all backpacks to Globals
-- - Late joiners receive full backpack list from host

local rpc = net.new_rpc_namespace()

local dropped_backpack = {}

-- Reference to base_storage module for side-by-side UI
local base_storage_module = nil

function dropped_backpack.set_base_storage(bs)
    base_storage_module = bs
end

-- Track all active backpacks (by GID)
-- Format: { [gid] = { entity = id, x = x, y = y, spell_data = "...", owner_name = "..." } }
local active_backpacks = {}

-- Next GID counter (host-assigned)
local next_gid = 1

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

local function init_spell_lookup()
    if next(spell_lookup) then return end  -- Already initialized
    
    dofile_once("data/scripts/gun/gun_actions.lua")
    if actions then
        for i, action in ipairs(actions) do
            spell_lookup[action.id] = {
                icon = action.sprite,
                type = action.type,
                name = action.name,
                description = action.description or "",
                mana = action.mana or 0,
                max_uses = action.max_uses or -1,
            }
        end
        print("[Survival] Spell lookup initialized with " .. #actions .. " spells")
    else
        print("[Survival] WARNING: Could not load gun_actions.lua")
    end
end

-- Currently open dropped backpack
local open_backpack_entity = nil
local open_backpack_spells = nil
local open_backpack_owner = "Unknown"

-- GUI for backpack interface
local gui = nil

-- Proximity prompt state
local nearby_backpack = nil
local show_prompt = false

-- Grid configuration (6x6 as requested)
local GRID_COLS = 6
local GRID_ROWS = 6
local SLOT_SIZE = 18  -- Slightly larger for visual clarity
local SLOT_PADDING = 1

-- Interaction radius (larger to avoid overlapping with wand pickup prompts)
local INTERACT_RADIUS = 60

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================

-- Parse spell data string into array of spell objects
function dropped_backpack.parse_spell_data(spell_data_string)
    local spells = {}
    if not spell_data_string or spell_data_string == "" then
        return spells
    end
    
    for spell_str in string.gmatch(spell_data_string, "[^;]+") do
        local action_id, icon = string.match(spell_str, "([^|]*)|?(.*)")
        if action_id and action_id ~= "" then
            table.insert(spells, {
                action_id = action_id,
                ui_sprite = icon or "",
            })
        end
    end
    
    return spells
end

-- Serialize spell array back to string
local function serialize_spell_array(spells)
    local spell_strings = {}
    for _, spell in ipairs(spells) do
        table.insert(spell_strings, (spell.action_id or "") .. "|" .. (spell.ui_sprite or ""))
    end
    return table.concat(spell_strings, ";")
end

-- Get GID from backpack entity
local function get_backpack_gid(entity)
    local all_storage = EntityGetComponentIncludingDisabled(entity, "VariableStorageComponent") or {}
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "backpack_gid" then
            return ComponentGetValue2(comp, "value_string")
        end
    end
    return nil
end

-- ============================================================================
-- HELPER FUNCTIONS (must be defined before use)
-- ============================================================================

-- Count entries in a table (pairs-based tables don't have # length)
local function count_table_entries(t)
    if not t then return 0 end
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count
end

-- ============================================================================
-- PERSISTENCE (Save/Load backpacks to Globals)
-- ============================================================================

-- Serialize all active backpacks for persistence
local function serialize_backpacks_for_persistence()
    local parts = {}
    for gid, data in pairs(active_backpacks) do
        -- Format: gid~x~y~spell_data~owner_name
        -- Using ~ as separator since spell_data uses | and ;
        local part = gid .. "~" .. 
                    tostring(data.x) .. "~" .. 
                    tostring(data.y) .. "~" .. 
                    (data.spell_data or "") .. "~" .. 
                    (data.owner_name or "Unknown")
        table.insert(parts, part)
    end
    return table.concat(parts, "###")
end

-- Deserialize backpacks from persistence
local function deserialize_backpacks_from_persistence(data_str)
    local backpacks = {}
    if not data_str or data_str == "" then
        return backpacks
    end
    
    for part in string.gmatch(data_str, "[^#]+") do
        -- Skip empty parts from ### separator
        if part ~= "" and part ~= "#" then
            local fields = {}
            for field in string.gmatch(part, "[^~]*") do
                table.insert(fields, field)
            end
            
            if #fields >= 5 then
                local gid = fields[1]
                backpacks[gid] = {
                    x = tonumber(fields[2]) or 0,
                    y = tonumber(fields[3]) or 0,
                    spell_data = fields[4] or "",
                    owner_name = fields[5] or "Unknown",
                    entity = nil,  -- Will be spawned
                }
            end
        end
    end
    
    return backpacks
end

-- Save backpacks to Globals (host only)
local function save_backpacks_to_globals()
    local data_str = serialize_backpacks_for_persistence()
    GlobalsSetValue("survival_dropped_backpacks", data_str)
    GlobalsSetValue("survival_dropped_backpacks_next_gid", tostring(next_gid))
    print("[Survival] Saved " .. count_table_entries(active_backpacks) .. " dropped backpacks to persistence")
end

-- Load backpacks from Globals and spawn entities (host only)
local function load_backpacks_from_globals()
    local data_str = GlobalsGetValue("survival_dropped_backpacks", "")
    local gid_str = GlobalsGetValue("survival_dropped_backpacks_next_gid", "1")
    next_gid = tonumber(gid_str) or 1
    
    if data_str ~= "" then
        local loaded = deserialize_backpacks_from_persistence(data_str)
        
        -- Spawn entities for each loaded backpack
        for gid, data in pairs(loaded) do
            local bp = EntityLoad(
                "mods/quant.ew/files/system/survival/entities/dropped_backpack.xml",
                data.x, data.y
            )
            
            if bp and bp ~= 0 then
                -- Set GID on entity
                local gid_comp = EntityAddComponent2(bp, "VariableStorageComponent", {
                    name = "backpack_gid",
                    value_string = gid,
                })
                
                -- Update storage components
                local all_storage = EntityGetComponentIncludingDisabled(bp, "VariableStorageComponent") or {}
                for _, comp in ipairs(all_storage) do
                    local name = ComponentGetValue2(comp, "name")
                    if name == "spell_data" then
                        ComponentSetValue2(comp, "value_string", data.spell_data)
                    elseif name == "owner_name" then
                        ComponentSetValue2(comp, "value_string", data.owner_name)
                    end
                end
                
                data.entity = bp
                active_backpacks[gid] = data
                print("[Survival] Loaded backpack GID " .. gid .. " at " .. data.x .. ", " .. data.y)
            end
        end
        
        print("[Survival] Loaded " .. count_table_entries(active_backpacks) .. " dropped backpacks from persistence")
        return true
    end
    return false
end

-- ============================================================================
-- INITIALIZATION
-- ============================================================================

function dropped_backpack.initialize()
    if ctx.is_host then
        -- Host loads from persistence
        if load_backpacks_from_globals() then
            print("[Survival] Host loaded dropped backpacks from persistence")
        else
            print("[Survival] Host has no persisted dropped backpacks")
        end
    end
end

function dropped_backpack.request_sync_from_host()
    if not ctx.is_host then
        print("[Survival] Requesting dropped backpack sync from host...")
        rpc.request_backpack_sync()
    end
end

-- ============================================================================
-- DROPPED BACKPACK CREATION (On Death)
-- ============================================================================

function dropped_backpack.create_at_death(player_data, x, y)
    print("[Survival] Creating dropped backpack at " .. x .. ", " .. y)
    
    -- Serialize the player's spell inventory
    local spells = dropped_backpack.serialize_spell_inventory(player_data)
    
    if #spells == 0 then
        print("[Survival] No spells to save in dropped backpack")
        return nil
    end
    
    -- Generate unique GID for this backpack
    local gid = tostring(ctx.my_id) .. "_" .. tostring(GameGetFrameNum())
    next_gid = next_gid + 1
    
    -- Spawn dropped backpack entity
    local bp_entity = EntityLoad(
        "mods/quant.ew/files/system/survival/entities/dropped_backpack.xml",
        x, y
    )
    
    if not bp_entity or bp_entity == 0 then
        print("[Survival] ERROR: Failed to load dropped_backpack.xml")
        return nil
    end
    
    -- Serialize spell data as simple delimited string (more reliable than bitser for simple data)
    -- Format: action_id1|icon1;action_id2|icon2;...
    local spell_strings = {}
    for _, spell in ipairs(spells) do
        table.insert(spell_strings, spell.action_id .. "|" .. spell.ui_sprite)
    end
    local spell_data_string = table.concat(spell_strings, ";")
    print("[Survival] Spell data string: " .. spell_data_string)
    
    -- Add GID component
    EntityAddComponent2(bp_entity, "VariableStorageComponent", {
        name = "backpack_gid",
        value_string = gid,
    })
    
    -- Find and update existing storage components (from XML)
    local all_storage = EntityGetComponentIncludingDisabled(bp_entity, "VariableStorageComponent") or {}
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "spell_data" then
            ComponentSetValue2(comp, "value_string", spell_data_string)
        elseif name == "owner_peer_id" then
            ComponentSetValue2(comp, "value_string", tostring(player_data.peer_id or ctx.my_id))
        elseif name == "owner_name" then
            ComponentSetValue2(comp, "value_string", player_data.name or "Unknown")
        end
    end
    
    -- Track in active backpacks
    local owner_name = player_data.name or "Unknown"
    active_backpacks[gid] = {
        entity = bp_entity,
        x = x,
        y = y,
        spell_data = spell_data_string,
        owner_name = owner_name,
    }
    
    print("[Survival] Dropped backpack created with GID " .. gid .. ", " .. #spells .. " spells")
    
    -- Host saves to persistence
    if ctx.is_host then
        save_backpacks_to_globals()
    end
    
    -- Notify network - send to OTHER players with GID
    rpc.dropped_backpack_created(gid, x, y, spell_data_string, owner_name)
    
    return bp_entity
end

-- ============================================================================
-- SPELL SERIALIZATION
-- ============================================================================

function dropped_backpack.serialize_spell_inventory(player_data)
    local spells = {}
    local player_entity = player_data.entity
    
    if not player_entity or not EntityGetIsAlive(player_entity) then
        return spells
    end
    
    local children = EntityGetAllChildren(player_entity) or {}
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_full" then
            local items = EntityGetAllChildren(child) or {}
            print("[Survival] Found " .. #items .. " items in inventory_full")
            
            for _, item in ipairs(items) do
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    local slot_x, slot_y = ComponentGetValue2(item_comp, "inventory_slot")
                    
                    -- Get the item name and ui_sprite for display
                    local item_name = ComponentGetValue2(item_comp, "item_name") or ""
                    local ui_sprite = ComponentGetValue2(item_comp, "ui_sprite") or ""
                    local filename = EntityGetFilename(item)
                    
                    -- For spell cards (actions), get the action_id to build icon path
                    local action_id = ""
                    local action_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemActionComponent")
                    if action_comp then
                        action_id = ComponentGetValue2(action_comp, "action_id") or ""
                        print("[Survival] Found action_id: " .. action_id)
                    else
                        print("[Survival] No ItemActionComponent found")
                    end
                    
                    -- Build icon path from action_id if we don't have ui_sprite
                    -- Icon filenames are LOWERCASE (e.g., light_bullet.png not LIGHT_BULLET.png)
                    local icon_path = ui_sprite
                    if (icon_path == "" or icon_path == nil) and action_id ~= "" then
                        local lowercase_action = string.lower(action_id)
                        icon_path = "data/ui_gfx/gun_actions/" .. lowercase_action .. ".png"
                        print("[Survival] Built icon path: " .. icon_path)
                    end
                    
                    -- Store simple data - use simple string keys
                    local spell_data = {}
                    spell_data.filename = filename or ""
                    spell_data.slot_x = slot_x or 0
                    spell_data.slot_y = slot_y or 0
                    spell_data.item_name = item_name or ""
                    spell_data.ui_sprite = icon_path or ""
                    spell_data.action_id = action_id or ""
                    
                    -- Only add if we have action_id OR valid filename
                    if spell_data.action_id ~= "" or spell_data.filename ~= "" then
                        table.insert(spells, spell_data)
                        print("[Survival] Serialized spell #" .. #spells .. ": action_id=" .. spell_data.action_id .. " icon=" .. spell_data.ui_sprite)
                    end
                end
            end
            break
        end
    end
    
    print("[Survival] Total spells serialized: " .. #spells)
    return spells
end

-- ============================================================================
-- DROPPED BACKPACK INTERACTION
-- ============================================================================

function dropped_backpack.open(backpack_entity)
    if not backpack_entity or not EntityGetIsAlive(backpack_entity) then
        print("[Survival] Cannot open - backpack entity invalid")
        return
    end
    
    -- Prevent opening same backpack multiple times
    if open_backpack_entity == backpack_entity then
        print("[Survival] Backpack already open")
        return
    end
    
    print("[Survival] Opening dropped backpack: " .. tostring(backpack_entity))
    
    -- Find the storage components
    local all_storage = EntityGetComponentIncludingDisabled(backpack_entity, "VariableStorageComponent") or {}
    local spell_data_string = nil
    local owner_name = "Unknown"
    
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "spell_data" then
            spell_data_string = ComponentGetValue2(comp, "value_string")
        elseif name == "owner_name" then
            owner_name = ComponentGetValue2(comp, "value_string")
        end
    end
    
    if not spell_data_string or spell_data_string == "" then
        GamePrint("Dropped backpack is empty!")
        return
    end
    
    print("[Survival] Raw spell data: " .. spell_data_string)
    
    -- Parse simple delimited format: action_id1|icon1;action_id2|icon2;...
    local spells = {}
    for spell_str in string.gmatch(spell_data_string, "[^;]+") do
        local action_id, icon = string.match(spell_str, "([^|]*)|?(.*)")
        if action_id and action_id ~= "" then
            local spell = {
                action_id = action_id,
                ui_sprite = icon or "",
            }
            -- Rebuild icon path if missing
            if spell.ui_sprite == "" then
                spell.ui_sprite = "data/ui_gfx/gun_actions/" .. string.lower(action_id) .. ".png"
            end
            table.insert(spells, spell)
            print("[Survival] Parsed spell: action_id=" .. spell.action_id .. " icon=" .. spell.ui_sprite)
        end
    end
    
    if #spells == 0 then
        GamePrint("Dropped backpack is empty!")
        return
    end
    
    open_backpack_entity = backpack_entity
    open_backpack_spells = spells
    open_backpack_owner = owner_name
    
    print("[Survival] Opened backpack with " .. #spells .. " spells")
    
    -- Create GUI if needed
    if not gui then
        gui = GuiCreate()
    end
end

function dropped_backpack.close()
    print("[Survival] Closing dropped backpack UI")
    open_backpack_entity = nil
    open_backpack_spells = nil
    open_backpack_owner = "Unknown"
end

function dropped_backpack.is_open()
    return open_backpack_entity ~= nil
end

-- ============================================================================
-- SPELL RETRIEVAL
-- ============================================================================

function dropped_backpack.take_spell(slot_index)
    if not open_backpack_entity or not open_backpack_spells then
        return false
    end
    
    if slot_index < 1 or slot_index > #open_backpack_spells then
        return false
    end
    
    local spell_data = open_backpack_spells[slot_index]
    if not spell_data then
        print("[Survival] Invalid spell data at slot " .. slot_index)
        return false
    end
    
    local player_entity = ctx.my_player.entity
    local x, y = EntityGetTransform(player_entity)
    
    -- Check for empty slot BEFORE creating the entity
    local empty_slot = find_empty_spell_slot(player_entity)
    if not empty_slot then
        GamePrint("Spell inventory full!")
        return false
    end
    
    local spell_entity = nil
    
    -- If this is an action card (has action_id), use CreateItemActionEntity
    if spell_data.action_id and spell_data.action_id ~= "" then
        -- Use the game's function to create a proper spell card
        spell_entity = CreateItemActionEntity(spell_data.action_id, x, y)
        print("[Survival] Created action entity: " .. spell_data.action_id)
    elseif spell_data.filename and spell_data.filename ~= "" then
        -- Load regular item from filename
        spell_entity = EntityLoad(spell_data.filename, x, y)
        print("[Survival] Loaded spell entity: " .. spell_data.filename)
    else
        print("[Survival] No valid action_id or filename for slot " .. slot_index)
        return false
    end
    
    if spell_entity and spell_entity ~= 0 then
        -- Add to player's spell inventory
        local children = EntityGetAllChildren(player_entity) or {}
        for _, child in ipairs(children) do
            if EntityGetName(child) == "inventory_full" then
                EntityAddChild(child, spell_entity)
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(spell_entity, "ItemComponent")
                if item_comp then
                    ComponentSetValue2(item_comp, "inventory_slot", empty_slot.x, empty_slot.y)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                    print("[Survival] Placed in inventory slot " .. empty_slot.x .. ", " .. empty_slot.y)
                end
                
                EntitySetComponentsWithTagEnabled(spell_entity, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(spell_entity, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(spell_entity, "enabled_in_inventory", true)
                
                break
            end
        end
        
        -- Remove from dropped backpack list
        table.remove(open_backpack_spells, slot_index)
        
        -- Update dropped backpack entity storage
        update_backpack_storage()
        
        -- Get GID for sync
        local gid = get_backpack_gid(open_backpack_entity)
        local new_spell_data = serialize_spell_array(open_backpack_spells)
        
        -- Sync to all players
        if gid then
            rpc.spell_taken_from_backpack(gid, slot_index, new_spell_data)
            
            -- Update active_backpacks tracking
            if active_backpacks[gid] then
                active_backpacks[gid].spell_data = new_spell_data
            end
        end
        
        -- Display name
        local display_name = spell_data.action_id
        if display_name == "" then
            display_name = spell_data.item_name
        end
        if display_name == "" or display_name:sub(1,1) == "$" then
            display_name = string.match(spell_data.filename or "", "([^/]+)%.xml$") or "spell"
        end
        GamePrint("Retrieved: " .. display_name)
        
        -- Check if backpack is now empty
        if open_backpack_spells and #open_backpack_spells == 0 then
            print("[Survival] Backpack emptied, destroying entity. GID=" .. tostring(gid))
            print("[Survival] open_backpack_entity=" .. tostring(open_backpack_entity))
            
            -- Store reference before closing UI
            local entity_to_kill = open_backpack_entity
            
            -- Notify all players to destroy via RPC
            if gid then
                print("[Survival] Calling rpc.backpack_destroyed with GID: " .. gid)
                rpc.backpack_destroyed(gid)
            end
            
            -- ALSO kill the entity we have open directly (in case RPC tracking is out of sync)
            if entity_to_kill and EntityGetIsAlive(entity_to_kill) then
                print("[Survival] Direct kill of open_backpack_entity: " .. tostring(entity_to_kill))
                EntityKill(entity_to_kill)
            end
            
            dropped_backpack.close()
            GamePrint("All spells retrieved! Backpack removed.")
        end
        
        return true
    else
        print("[Survival] Failed to create spell entity")
    end
    
    return false
end

function dropped_backpack.take_all()
    if not open_backpack_entity or not open_backpack_spells then
        return
    end
    
    local count = 0
    local total = #open_backpack_spells
    
    -- Take spells one at a time (always from index 1 since list shrinks)
    for i = 1, total do
        -- Check if backpack was closed (take_spell closes it when empty)
        if not open_backpack_spells then
            break
        end
        
        if #open_backpack_spells > 0 then
            if dropped_backpack.take_spell(1) then
                count = count + 1
            else
                break  -- Stop if we can't take any more
            end
        end
    end
    
    if count > 0 then
        GamePrint("Retrieved " .. count .. " spells!")
    end
end

function find_empty_spell_slot(player_entity)
    -- Find an empty slot in the spell inventory
    local used_slots = {}
    
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_full" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    local sx, sy = ComponentGetValue2(item_comp, "inventory_slot")
                    used_slots[sy * 16 + sx] = true
                end
            end
            break
        end
    end
    
    -- Find first empty slot (spell inventory is 16x4 = 64 slots)
    for y = 0, 3 do
        for x = 0, 15 do
            if not used_slots[y * 16 + x] then
                return { x = x, y = y }
            end
        end
    end
    
    -- No empty slot found - inventory is full!
    return nil
end

function update_backpack_storage()
    if not open_backpack_entity or not EntityGetIsAlive(open_backpack_entity) then
        return
    end
    
    if not open_backpack_spells then
        return
    end
    
    -- Serialize to simple delimited format
    local spell_strings = {}
    for _, spell in ipairs(open_backpack_spells) do
        table.insert(spell_strings, (spell.action_id or "") .. "|" .. (spell.ui_sprite or ""))
    end
    local new_data = table.concat(spell_strings, ";")
    
    local all_storage = EntityGetComponentIncludingDisabled(open_backpack_entity, "VariableStorageComponent") or {}
    
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "spell_data" then
            ComponentSetValue2(comp, "value_string", new_data)
            break
        end
    end
end

-- ============================================================================
-- UI RENDERING (6x6 Grid with Take All button)
-- ============================================================================

function dropped_backpack.render_ui()
    if not open_backpack_entity or not open_backpack_spells or not gui then
        return
    end
    
    -- Check if backpack entity is still alive
    if not EntityGetIsAlive(open_backpack_entity) then
        dropped_backpack.close()
        return
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Calculate panel size
    local grid_w = GRID_COLS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local grid_h = GRID_ROWS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local header_h = 20
    local footer_h = 25
    local panel_w = grid_w + 20
    local panel_h = header_h + grid_h + footer_h + 10
    
    -- Position the panel - if base_storage UI is also open, position on RIGHT side
    local panel_x
    local panel_y = (screen_h - panel_h) / 2
    local side_by_side_gap = 10
    
    if base_storage_module and base_storage_module.is_open() then
        -- Position on RIGHT side of screen center
        panel_x = (screen_w / 2) + side_by_side_gap
    else
        -- Center the panel normally
        panel_x = (screen_w - panel_w) / 2
    end
    
    -- Background panel (higher Z = behind)
    GuiZSetForNextWidget(gui, 20)
    GuiImageNinePiece(gui, 1000, panel_x, panel_y, panel_w, panel_h, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Header: Title and close button (lower Z = in front)
    local spell_count = open_backpack_spells and #open_backpack_spells or 0
    local title = open_backpack_owner .. "'s Dropped Items (" .. spell_count .. ")"
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, panel_x + 10, panel_y + 5, title)
    
    -- Close button [X]
    GuiZSetForNextWidget(gui, -101)
    if GuiButton(gui, 1001, panel_x + panel_w - 20, panel_y + 5, "[X]") then
        dropped_backpack.close()
        return
    end
    
    -- Grid area
    local grid_x = panel_x + 10
    local grid_y = panel_y + header_h
    
    -- Initialize spell lookup
    init_spell_lookup()
    
    -- Render 6x6 grid (always show all slots)
    local slot_index = 1
    local hovered_spell = nil
    
    for row = 0, GRID_ROWS - 1 do
        for col = 0, GRID_COLS - 1 do
            local sx = grid_x + col * (SLOT_SIZE + SLOT_PADDING)
            local sy = grid_y + row * (SLOT_SIZE + SLOT_PADDING)
            
            local widget_id = 2000 + row * GRID_COLS + col
            
            -- If there's a spell in this slot
            if open_backpack_spells and slot_index <= #open_backpack_spells then
                local spell = open_backpack_spells[slot_index]
                local current_slot = slot_index  -- Capture for click handler
                
                -- Get icon from spell_lookup (same as EZWand.lua and InventoryBags)
                local icon_path = "data/ui_gfx/gun_actions/unidentified.png"
                if spell and spell.action_id and spell.action_id ~= "" then
                    local lookup = spell_lookup[spell.action_id]
                    if lookup and lookup.icon then
                        icon_path = lookup.icon
                    end
                end
                
                -- Clickable slot background (like InventoryBags does)
                local clicked = GuiImageButton(gui, widget_id, sx, sy, "", "data/ui_gfx/inventory/inventory_box.png")
                local _, _, hovered, bx, by, bw, bh = GuiGetPreviousWidgetInfo(gui)
                
                -- Get icon dimensions to center it
                local icon_w, icon_h = GuiGetImageDimensions(gui, icon_path, 1)
                local icon_x = bx + (bw / 2) - (icon_w / 2)
                local icon_y = by + (bh / 2) - (icon_h / 2)
                
                -- Show the spell icon centered ON TOP of the slot
                GuiZSetForNextWidget(gui, -10)
                GuiImage(gui, widget_id + 500, icon_x, icon_y, icon_path, 1, 1, 1)
                
                if clicked then
                    print("[Survival] Taking spell from slot " .. current_slot)
                    dropped_backpack.take_spell(current_slot)
                    -- Don't close UI - allows taking multiple items
                    -- UI will auto-close when backpack is empty (handled in take_spell)
                    return  -- Return to refresh UI on next frame
                end
                
                -- Track hovered spell for tooltip
                if hovered and spell then
                    hovered_spell = spell
                end
            else
                -- Empty slot background
                GuiImage(gui, widget_id, sx, sy, "data/ui_gfx/inventory/inventory_box.png", 1, 1, 1)
            end
            
            slot_index = slot_index + 1
        end
    end
    
    -- Render tooltip for hovered spell (like the game's inventory)
    if hovered_spell then
        local tooltip_x = panel_x + panel_w + 5
        local tooltip_y = panel_y
        
        -- Helper function for text with shadow
        local function gui_text_shadow(x, y, text, z)
            z = z or -101
            GuiColorSetForNextWidget(gui, 0.8, 0.8, 0.8, 1)
            GuiZSetForNextWidget(gui, z)
            GuiText(gui, x, y, text)
        end
        
        GuiBeginAutoBox(gui)
        GuiLayoutBeginHorizontal(gui, tooltip_x, tooltip_y, true)
        GuiLayoutBeginVertical(gui, 0, 0)
        
        local lookup = spell_lookup[hovered_spell.action_id]
        if lookup then
            -- Spell name (uppercase)
            local spell_name = GameTextGetTranslatedOrNot(lookup.name or hovered_spell.action_id)
            GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
            GuiZSetForNextWidget(gui, -101)
            GuiText(gui, 0, 0, spell_name:upper())
            
            -- Description
            local desc = GameTextGetTranslatedOrNot(lookup.description or "")
            if desc and desc ~= "" then
                GuiZSetForNextWidget(gui, -101)
                GuiText(gui, 0, -4, " ")
                GuiColorSetForNextWidget(gui, 0.7, 0.7, 0.7, 1)
                GuiZSetForNextWidget(gui, -101)
                GuiText(gui, 0, 0, desc)
            end
            
            -- Spacer
            GuiZSetForNextWidget(gui, -101)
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
            GuiZSetForNextWidget(gui, -101)
            GuiText(gui, 0, 0, (hovered_spell.action_id or "SPELL"):upper())
        end
        
        -- Footer: Click to take
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, 0, -4, " ")
        GuiColorSetForNextWidget(gui, 0.6, 0.6, 0.6, 1)
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, 0, 0, "Click to take")
        
        GuiLayoutEnd(gui)
        GuiLayoutEnd(gui)
        GuiZSetForNextWidget(gui, -100)
        GuiEndAutoBoxNinePiece(gui)
    end
    
    -- Footer: Take All button and item count
    local footer_y = grid_y + grid_h + 5
    
    GuiZSetForNextWidget(gui, -101)
    if GuiButton(gui, 1002, panel_x + 10, footer_y, "[ Take All ]") then
        dropped_backpack.take_all()
        return
    end
    
    -- Spell count
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, panel_x + panel_w - 60, footer_y, spell_count .. " items")
    
    -- Close on Escape key
    if InputIsKeyJustDown(41) then  -- Escape
        dropped_backpack.close()
    end
end

-- ============================================================================
-- RPC FUNCTIONS
-- ============================================================================

-- Backpack created - received by OTHER players
rpc.opts_reliable()
function rpc.dropped_backpack_created(gid, x, y, spell_data, owner_name)
    -- Don't create if we already have this backpack (we're the creator)
    if active_backpacks[gid] then
        print("[Survival] RPC: Backpack GID " .. gid .. " already exists locally, skipping")
        return
    end
    
    print("[Survival] RPC: Creating remote backpack GID " .. gid .. " for " .. owner_name)
    
    local bp = EntityLoad(
        "mods/quant.ew/files/system/survival/entities/dropped_backpack.xml",
        x, y
    )
    
    if bp and bp ~= 0 then
        -- Add GID component
        EntityAddComponent2(bp, "VariableStorageComponent", {
            name = "backpack_gid",
            value_string = gid,
        })
        
        -- Update storage components
        local all_storage = EntityGetComponentIncludingDisabled(bp, "VariableStorageComponent") or {}
        for _, comp in ipairs(all_storage) do
            local name = ComponentGetValue2(comp, "name")
            if name == "spell_data" then
                ComponentSetValue2(comp, "value_string", spell_data)
            elseif name == "owner_name" then
                ComponentSetValue2(comp, "value_string", owner_name)
            end
        end
        
        -- Track in active backpacks
        active_backpacks[gid] = {
            entity = bp,
            x = x,
            y = y,
            spell_data = spell_data,
            owner_name = owner_name,
        }
    end
    
    GamePrint(owner_name .. "'s dropped backpack appeared!")
end

-- Spell taken from backpack - sync to all players
rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.spell_taken_from_backpack(gid, slot_index, new_spell_data)
    local backpack_data = active_backpacks[gid]
    if not backpack_data then
        print("[Survival] RPC: Unknown backpack GID " .. gid)
        return
    end
    
    -- Update the spell data
    backpack_data.spell_data = new_spell_data
    
    -- Update entity if it exists
    if backpack_data.entity and EntityGetIsAlive(backpack_data.entity) then
        local all_storage = EntityGetComponentIncludingDisabled(backpack_data.entity, "VariableStorageComponent") or {}
        for _, comp in ipairs(all_storage) do
            local name = ComponentGetValue2(comp, "name")
            if name == "spell_data" then
                ComponentSetValue2(comp, "value_string", new_spell_data)
            end
        end
    end
    
    -- Update UI if this backpack is open
    if open_backpack_entity and backpack_data.entity == open_backpack_entity then
        -- Re-parse spells from updated data
        open_backpack_spells = dropped_backpack.parse_spell_data(new_spell_data)
        
        -- Close if empty
        if #open_backpack_spells == 0 then
            dropped_backpack.close()
        end
    end
    
    -- Host saves to persistence
    if ctx.is_host then
        save_backpacks_to_globals()
    end
end

-- Backpack destroyed (all spells taken)
rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.backpack_destroyed(gid)
    print("[Survival] rpc.backpack_destroyed called with GID: " .. tostring(gid))
    
    -- Debug: list all active backpacks
    print("[Survival] Active backpacks count: " .. count_table_entries(active_backpacks))
    for k, v in pairs(active_backpacks) do
        print("[Survival]   - GID: " .. tostring(k) .. " entity: " .. tostring(v.entity))
    end
    
    local backpack_data = active_backpacks[gid]
    if backpack_data then
        print("[Survival] Found backpack data for GID: " .. gid .. ", entity: " .. tostring(backpack_data.entity))
        
        -- Kill entity if it exists
        if backpack_data.entity and EntityGetIsAlive(backpack_data.entity) then
            print("[Survival] Killing backpack entity: " .. tostring(backpack_data.entity))
            EntityKill(backpack_data.entity)
            
            -- Double-check it's dead
            if EntityGetIsAlive(backpack_data.entity) then
                print("[Survival] WARNING: Entity still alive after EntityKill!")
            else
                print("[Survival] Entity confirmed dead")
            end
        else
            print("[Survival] Entity already dead or nil (entity=" .. tostring(backpack_data.entity) .. ")")
        end
        
        -- Close UI if this backpack was open
        if open_backpack_entity and backpack_data.entity == open_backpack_entity then
            print("[Survival] Closing open backpack UI")
            dropped_backpack.close()
        end
        
        -- Remove from tracking
        active_backpacks[gid] = nil
        print("[Survival] Removed GID from active_backpacks")
        
        -- Host saves to persistence
        if ctx.is_host then
            save_backpacks_to_globals()
        end
        
        print("[Survival] Backpack GID " .. gid .. " destroyed successfully")
    else
        print("[Survival] WARNING: No backpack data found for GID: " .. tostring(gid))
        
        -- Fallback: try to find and kill any backpack entity at this position
        -- This handles cases where tracking got out of sync
        local all_backpacks = EntityGetWithTag("survival_dropped_backpack") or {}
        print("[Survival] Found " .. #all_backpacks .. " backpack entities in world")
        for _, bp in ipairs(all_backpacks) do
            local bp_gid = get_backpack_gid(bp)
            print("[Survival]   - Entity " .. tostring(bp) .. " has GID: " .. tostring(bp_gid))
            if bp_gid == gid then
                print("[Survival] Found matching entity by GID scan, killing it")
                EntityKill(bp)
            end
        end
    end
end

-- Request sync from host (for late joiners)
rpc.opts_reliable()
function rpc.request_backpack_sync()
    if ctx.is_host then
        print("[Survival] Backpack sync requested by peer " .. tostring(ctx.rpc_peer_id))
        -- Send all active backpacks
        for gid, data in pairs(active_backpacks) do
            rpc.dropped_backpack_created(gid, data.x, data.y, data.spell_data, data.owner_name)
        end
    end
end

-- ============================================================================
-- PROXIMITY PROMPT SYSTEM
-- ============================================================================

-- Find the distance to the closest vanilla pickable item
local function get_closest_vanilla_item_distance(player_x, player_y)
    local closest_dist = 9999
    local search_radius = 50
    
    -- Check physics items (potions, wands, etc)
    local items = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "item_physics") or {}
    for _, item in ipairs(items) do
        -- Skip our own dropped backpacks
        if not EntityHasTag(item, "survival_dropped_backpack") then
            local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
            if item_comp then
                local is_pickable = ComponentGetValue2(item_comp, "is_pickable")
                if is_pickable then
                    local ix, iy = EntityGetTransform(item)
                    if ix and iy then
                        local dist = math.sqrt((player_x - ix)^2 + (player_y - iy)^2)
                        if dist < closest_dist then
                            closest_dist = dist
                        end
                    end
                end
            end
        end
    end
    
    -- Check wands
    local wands = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "wand") or {}
    for _, wand in ipairs(wands) do
        local physics = EntityGetComponent(wand, "PhysicsBodyComponent")
        if physics then
            local wx, wy = EntityGetTransform(wand)
            if wx and wy then
                local dist = math.sqrt((player_x - wx)^2 + (player_y - wy)^2)
                if dist < closest_dist then
                    closest_dist = dist
                end
            end
        end
    end
    
    -- Check spell cards on ground
    local spells = EntityGetInRadiusWithTag(player_x, player_y, search_radius, "card_action") or {}
    for _, spell in ipairs(spells) do
        local physics = EntityGetComponent(spell, "SimplePhysicsComponent")
        if physics then
            local sx, sy = EntityGetTransform(spell)
            if sx and sy then
                local dist = math.sqrt((player_x - sx)^2 + (player_y - sy)^2)
                if dist < closest_dist then
                    closest_dist = dist
                end
            end
        end
    end
    
    return closest_dist
end

-- Check if player is near a dropped backpack and update prompt state
function dropped_backpack.check_proximity()
    show_prompt = false
    nearby_backpack = nil
    
    -- Don't show prompt if UI is already open
    if open_backpack_entity then
        return false
    end
    
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return false
    end
    
    local px, py = EntityGetTransform(ctx.my_player.entity)
    
    -- Find nearby dropped backpacks
    local backpacks = EntityGetInRadiusWithTag(px, py, INTERACT_RADIUS, "survival_dropped_backpack")
    if backpacks and #backpacks > 0 then
        -- Find the closest backpack
        local closest_backpack = nil
        local closest_backpack_dist = 9999
        
        for _, bp in ipairs(backpacks) do
            local bx, by = EntityGetTransform(bp)
            if bx and by then
                local dist = math.sqrt((px - bx)^2 + (py - by)^2)
                if dist < closest_backpack_dist then
                    closest_backpack_dist = dist
                    closest_backpack = bp
                end
            end
        end
        
        if closest_backpack then
            -- Note: We don't check vanilla item distance here because:
            -- 1. Dropped wands are always near the backpack (from death)
            -- 2. Player can pick up wands with vanilla E, then use our E for backpack
            -- 3. Our prompt appears slightly lower so they don't fully overlap
            nearby_backpack = closest_backpack
            show_prompt = true
            return true
        end
    end
    
    return false
end

-- Render the "Press E to open" prompt
function dropped_backpack.render_prompt()
    if not show_prompt or not nearby_backpack then
        return
    end
    
    -- Create GUI if needed
    if gui == nil then
        gui = GuiCreate()
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Get owner name for the prompt
    local owner = "Dropped Items"
    local all_storage = EntityGetComponentIncludingDisabled(nearby_backpack, "VariableStorageComponent") or {}
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "owner_name" then
            owner = ComponentGetValue2(comp, "value_string") or "Unknown"
            break
        end
    end
    
    local text = "[ E ] Open " .. owner .. "'s Dropped Items"
    local text_w, text_h = GuiGetTextDimensions(gui, text)
    
    -- Position at bottom center of screen (like vanilla pickup prompts)
    local x = (screen_w - text_w) / 2
    local y = screen_h - 30
    
    -- Draw a semi-transparent background (NonInteractive so it doesn't block mouse clicks)
    GuiZSetForNextWidget(gui, -50)
    GuiOptionsAddForNextWidget(gui, 2)  -- GUI_OPTION.NonInteractive
    GuiImageNinePiece(gui, 9000, x - 5, y - 2, text_w + 10, text_h + 4, 0.7,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Draw the text (NonInteractive so it doesn't block mouse clicks)
    GuiZSetForNextWidget(gui, -51)
    GuiOptionsAddForNextWidget(gui, 2)  -- GUI_OPTION.NonInteractive
    GuiText(gui, x, y, text)
end

-- Get the nearby backpack (for opening via E key)
function dropped_backpack.get_nearby_backpack()
    return nearby_backpack
end

-- Cleanup function - removes any empty backpack entities that weren't properly destroyed
-- This is a safety net for sync issues
local last_cleanup_frame = 0
local CLEANUP_INTERVAL = 120  -- Every 2 seconds

function dropped_backpack.cleanup_empty_backpacks()
    local current_frame = GameGetFrameNum()
    if current_frame - last_cleanup_frame < CLEANUP_INTERVAL then
        return
    end
    last_cleanup_frame = current_frame
    
    -- Find all backpack entities in the world
    local all_backpacks = EntityGetWithTag("survival_dropped_backpack") or {}
    
    for _, bp in ipairs(all_backpacks) do
        if EntityGetIsAlive(bp) then
            -- Check if this backpack has any spells
            local spell_data = ""
            local all_storage = EntityGetComponentIncludingDisabled(bp, "VariableStorageComponent") or {}
            for _, comp in ipairs(all_storage) do
                local name = ComponentGetValue2(comp, "name")
                if name == "spell_data" then
                    spell_data = ComponentGetValue2(comp, "value_string") or ""
                    break
                end
            end
            
            -- If spell_data is empty, this backpack should be destroyed
            if spell_data == "" then
                print("[Survival] Cleanup: Found empty backpack entity " .. tostring(bp) .. ", destroying")
                EntityKill(bp)
                
                -- Also remove from active_backpacks if tracked
                local gid = get_backpack_gid(bp)
                if gid and active_backpacks[gid] then
                    active_backpacks[gid] = nil
                    print("[Survival] Cleanup: Removed GID " .. gid .. " from tracking")
                end
            end
        end
    end
end

return dropped_backpack

