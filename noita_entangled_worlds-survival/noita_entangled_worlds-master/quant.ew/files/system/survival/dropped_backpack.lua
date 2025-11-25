-- Dropped Backpack System for Survival Mode
-- Creates a dropped backpack entity on death containing the player's spells
-- Players can interact with dropped backpacks to retrieve spells

local bitser = dofile_once("mods/quant.ew/files/lib/bitser.lua")
local rpc = net.new_rpc_namespace()

local dropped_backpack = {}

-- Currently open dropped backpack
local open_dropped_backpack = nil
local open_dropped_backpack_spells = nil

-- GUI for backpack interface
local gui = nil

-- Grid configuration
local GRID_COLS = 6
local GRID_ROWS = 4
local SLOT_SIZE = 20
local SLOT_PADDING = 2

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
    
    -- Spawn dropped backpack entity
    local bp_entity = EntityLoad(
        "mods/quant.ew/files/system/survival/entities/dropped_backpack.xml",
        x, y
    )
    
    if not bp_entity or bp_entity == 0 then
        -- Fallback: create a simple entity
        bp_entity = EntityCreateNew("survival_dropped_backpack")
        EntitySetTransform(bp_entity, x, y)
        EntityAddTag(bp_entity, "survival_dropped_backpack")
        
        -- Add visual (use stash sprite from game assets)
        EntityAddComponent2(bp_entity, "SpriteComponent", {
            image_file = "data/buildings_gfx/stash.png",
            z_index = 10,
        })
        
        -- Add physics
        EntityAddComponent2(bp_entity, "VelocityComponent", {})
        
        -- Make interactable
        EntityAddComponent2(bp_entity, "InteractableComponent", {
            name = "survival_dropped_backpack",
            ui_text = "$survival_open_dropped_backpack",
            radius = 20,
        })
    end
    
    -- Store serialized spell data in the entity
    local spell_data_string = bitser.dumps(spells)
    
    EntityAddComponent2(bp_entity, "VariableStorageComponent", {
        name = "spell_data",
        value_string = spell_data_string,
    })
    
    -- Store owner info
    EntityAddComponent2(bp_entity, "VariableStorageComponent", {
        name = "owner_peer_id",
        value_string = player_data.peer_id or ctx.my_id,
    })
    
    EntityAddComponent2(bp_entity, "VariableStorageComponent", {
        name = "owner_name",
        value_string = player_data.name or "Unknown",
    })
    
    -- Add interaction script
    EntityAddComponent2(bp_entity, "LuaComponent", {
        script_interacting = "mods/quant.ew/files/system/survival/dropped_backpack_interact.lua",
    })
    
    print("[Survival] Dropped backpack created with " .. #spells .. " spells")
    
    -- Notify network
    rpc.dropped_backpack_created(x, y, spell_data_string, player_data.name or "Unknown")
    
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
            
            for _, item in ipairs(items) do
                local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
                if item_comp then
                    local slot_x, slot_y = ComponentGetValue2(item_comp, "inventory_slot")
                    
                    -- Serialize the spell entity
                    local spell_data = {
                        serialized = util.serialize_entity(item),
                        slot_x = slot_x,
                        slot_y = slot_y,
                        filename = EntityGetFilename(item),
                    }
                    
                    table.insert(spells, spell_data)
                end
            end
            break
        end
    end
    
    return spells
end

-- ============================================================================
-- DROPPED BACKPACK INTERACTION
-- ============================================================================

function dropped_backpack.open(backpack_entity)
    if not backpack_entity or not EntityGetIsAlive(backpack_entity) then
        return
    end
    
    print("[Survival] Opening dropped backpack")
    
    -- Get spell data from entity
    local storage = EntityGetFirstComponentIncludingDisabled(
        backpack_entity, "VariableStorageComponent", "spell_data"
    )
    
    -- Find the correct storage component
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
    
    -- Deserialize spells
    local success, spells = pcall(function()
        return bitser.loads(spell_data_string)
    end)
    
    if not success or not spells then
        GamePrint("Error reading dropped backpack contents")
        return
    end
    
    open_dropped_backpack = backpack_entity
    open_dropped_backpack_spells = spells
    
    GamePrint("Opened " .. owner_name .. "'s dropped backpack (" .. #spells .. " spells)")
    
    -- Create GUI if needed
    if not gui then
        gui = GuiCreate()
    end
end

function dropped_backpack.close()
    open_dropped_backpack = nil
    open_dropped_backpack_spells = nil
end

function dropped_backpack.is_open()
    return open_dropped_backpack ~= nil
end

-- ============================================================================
-- SPELL RETRIEVAL
-- ============================================================================

function dropped_backpack.take_spell(slot_index)
    if not open_dropped_backpack or not open_dropped_backpack_spells then
        return false
    end
    
    if slot_index < 1 or slot_index > #open_dropped_backpack_spells then
        return false
    end
    
    local spell_data = open_dropped_backpack_spells[slot_index]
    if not spell_data then
        return false
    end
    
    local player_entity = ctx.my_player.entity
    local x, y = EntityGetTransform(player_entity)
    
    -- Deserialize the spell entity
    local spell_entity = util.deserialize_entity(spell_data.serialized, x, y)
    
    if spell_entity and spell_entity ~= 0 then
        -- Add to player's spell inventory
        local children = EntityGetAllChildren(player_entity) or {}
        for _, child in ipairs(children) do
            if EntityGetName(child) == "inventory_full" then
                EntityAddChild(child, spell_entity)
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(spell_entity, "ItemComponent")
                if item_comp then
                    -- Find an empty slot
                    local empty_slot = find_empty_spell_slot(player_entity)
                    ComponentSetValue2(item_comp, "inventory_slot", empty_slot.x, empty_slot.y)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                end
                
                EntitySetComponentsWithTagEnabled(spell_entity, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(spell_entity, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(spell_entity, "enabled_in_inventory", true)
                
                break
            end
        end
        
        -- Remove from dropped backpack
        table.remove(open_dropped_backpack_spells, slot_index)
        
        -- Update dropped backpack entity
        update_dropped_backpack_storage()
        
        GamePrint("Spell retrieved!")
        
        -- Sync
        rpc.spell_taken_from_dropped_backpack(open_dropped_backpack, slot_index)
        
        -- If dropped backpack is empty, destroy it
        if #open_dropped_backpack_spells == 0 then
            EntityKill(open_dropped_backpack)
            dropped_backpack.close()
            GamePrint("Dropped backpack emptied and removed")
        end
        
        return true
    end
    
    return false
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
    
    -- Find first empty slot
    for y = 0, 3 do
        for x = 0, 15 do
            if not used_slots[y * 16 + x] then
                return { x = x, y = y }
            end
        end
    end
    
    return { x = 0, y = 0 }  -- Fallback
end

function update_dropped_backpack_storage()
    if not open_dropped_backpack or not EntityGetIsAlive(open_dropped_backpack) then
        return
    end
    
    local all_storage = EntityGetComponentIncludingDisabled(open_dropped_backpack, "VariableStorageComponent") or {}
    
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "spell_data" then
            local new_data = bitser.dumps(open_dropped_backpack_spells)
            ComponentSetValue2(comp, "value_string", new_data)
            break
        end
    end
end

-- ============================================================================
-- UI RENDERING
-- ============================================================================

function dropped_backpack.render_ui()
    if not open_dropped_backpack or not open_dropped_backpack_spells or not gui then
        return
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Calculate panel position (centered)
    local panel_w = GRID_COLS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local panel_h = GRID_ROWS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING + 30  -- +30 for header
    local panel_x = (screen_w - panel_w) / 2
    local panel_y = (screen_h - panel_h) / 2
    
    -- Background
    GuiZSetForNextWidget(gui, -100)
    GuiImageNinePiece(gui, 1000, panel_x - 5, panel_y - 5, panel_w + 10, panel_h + 10, 1,
        "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Title
    GuiText(gui, panel_x + 5, panel_y + 5, "Dropped Backpack Contents")
    
    -- Close button
    if GuiButton(gui, 1001, panel_x + panel_w - 15, panel_y + 5, "[X]") then
        dropped_backpack.close()
        return
    end
    
    -- Render spell slots
    local slot_y_start = panel_y + 25
    local slot_index = 1
    
    for row = 0, GRID_ROWS - 1 do
        for col = 0, GRID_COLS - 1 do
            local slot_x = panel_x + SLOT_PADDING + col * (SLOT_SIZE + SLOT_PADDING)
            local slot_y = slot_y_start + row * (SLOT_SIZE + SLOT_PADDING)
            
            local widget_id = 2000 + row * GRID_COLS + col
            
            -- Slot background
            GuiZSetForNextWidget(gui, -99)
            GuiImageNinePiece(gui, widget_id, slot_x, slot_y, SLOT_SIZE, SLOT_SIZE, 1,
                "data/ui_gfx/decorations/9piece1_gray.png")
            
            -- Spell in slot
            if slot_index <= #open_dropped_backpack_spells then
                local spell = open_dropped_backpack_spells[slot_index]
                
                -- Try to show spell icon
                -- For now, just show a placeholder and the filename
                GuiZSetForNextWidget(gui, -98)
                GuiImage(gui, widget_id + 1000, slot_x + 2, slot_y + 2,
                    "data/ui_gfx/inventory/item_bg_yellow.png", 1, 0.8, 0)
                
                -- Click to take spell
                GuiOptionsAddForNextWidget(gui, 4)  -- GUI_OPTION.ClickCaptured
                local clicked = GuiButton(gui, widget_id + 2000, slot_x, slot_y, "")
                
                if clicked then
                    dropped_backpack.take_spell(slot_index)
                end
                
                -- Tooltip with spell name
                local _, _, hovered = GuiGetPreviousWidgetInfo(gui)
                if hovered then
                    local name = spell.filename or "Unknown Spell"
                    -- Extract just the filename
                    name = string.match(name, "([^/]+)%.xml$") or name
                    GuiTooltip(gui, name, "Click to take")
                end
            end
            
            slot_index = slot_index + 1
        end
    end
    
    -- Instructions
    GuiText(gui, panel_x + 5, panel_y + panel_h - 15, "Click spell to take, [X] to close")
    
    -- Close on Escape
    if InputIsKeyJustDown(41) then  -- Escape
        dropped_backpack.close()
    end
end

-- ============================================================================
-- RPC FUNCTIONS
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.dropped_backpack_created(x, y, spell_data, owner_name)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player's dropped backpack appeared
        -- Spawn it locally for visibility
        local bp = EntityCreateNew("survival_dropped_backpack_remote")
        EntitySetTransform(bp, x, y)
        EntityAddTag(bp, "survival_dropped_backpack")
        
        -- Use stash sprite from game assets
        EntityAddComponent2(bp, "SpriteComponent", {
            image_file = "data/buildings_gfx/stash.png",
            z_index = 10,
        })
        
        EntityAddComponent2(bp, "VariableStorageComponent", {
            name = "spell_data",
            value_string = spell_data,
        })
        
        EntityAddComponent2(bp, "VariableStorageComponent", {
            name = "owner_name",
            value_string = owner_name,
        })
        
        GamePrint(owner_name .. "'s dropped backpack appeared!")
    end
end

rpc.opts_reliable()
function rpc.spell_taken_from_dropped_backpack(backpack_id, slot_index)
    -- Another player took a spell, update local state if we have this dropped backpack open
    if open_dropped_backpack == backpack_id and open_dropped_backpack_spells then
        table.remove(open_dropped_backpack_spells, slot_index)
        
        if #open_dropped_backpack_spells == 0 then
            dropped_backpack.close()
        end
    end
end

return dropped_backpack

