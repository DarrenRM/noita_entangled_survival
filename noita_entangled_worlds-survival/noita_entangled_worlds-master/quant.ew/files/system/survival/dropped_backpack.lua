-- Dropped Backpack System for Survival Mode
-- Creates a dropped backpack entity on death containing the player's spells
-- Players can interact with dropped backpacks to retrieve spells via a 6x6 inventory UI

local bitser = dofile_once("mods/quant.ew/files/lib/bitser.lua")
local rpc = net.new_rpc_namespace()

local dropped_backpack = {}

-- Currently open dropped backpack
local open_backpack_entity = nil
local open_backpack_spells = nil
local open_backpack_owner = "Unknown"

-- GUI for backpack interface
local gui = nil

-- Grid configuration (6x6 as requested)
local GRID_COLS = 6
local GRID_ROWS = 6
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
        print("[Survival] ERROR: Failed to load dropped_backpack.xml")
        return nil
    end
    
    -- Store serialized spell data in the existing VariableStorageComponent
    local spell_data_string = bitser.dumps(spells)
    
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
    
    print("[Survival] Dropped backpack created with " .. #spells .. " spells")
    
    -- Notify network (don't create duplicate on local machine)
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
                    
                    -- Get the item name for display
                    local item_name = ComponentGetValue2(item_comp, "item_name") or ""
                    local filename = EntityGetFilename(item)
                    
                    -- Serialize the spell entity
                    local spell_data = {
                        serialized = util.serialize_entity(item),
                        slot_x = slot_x,
                        slot_y = slot_y,
                        filename = filename,
                        item_name = item_name,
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
    
    -- Deserialize spells
    local success, spells = pcall(function()
        return bitser.loads(spell_data_string)
    end)
    
    if not success or not spells then
        print("[Survival] Error deserializing spell data: " .. tostring(spells))
        GamePrint("Error reading dropped backpack contents")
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
        
        -- Remove from dropped backpack list
        table.remove(open_backpack_spells, slot_index)
        
        -- Update dropped backpack entity storage
        update_backpack_storage()
        
        -- Sync
        rpc.spell_taken_from_dropped_backpack(open_backpack_entity, slot_index)
        
        -- Check if backpack is now empty
        if #open_backpack_spells == 0 then
            print("[Survival] Backpack emptied, destroying entity")
            EntityKill(open_backpack_entity)
            dropped_backpack.close()
            GamePrint("All spells retrieved! Backpack removed.")
        end
        
        return true
    end
    
    return false
end

function dropped_backpack.take_all()
    if not open_backpack_entity or not open_backpack_spells then
        return
    end
    
    local count = 0
    -- Take spells from end to beginning (so indices don't shift during removal)
    while #open_backpack_spells > 0 do
        if dropped_backpack.take_spell(1) then
            count = count + 1
        else
            break  -- Stop if we can't take any more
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

function update_backpack_storage()
    if not open_backpack_entity or not EntityGetIsAlive(open_backpack_entity) then
        return
    end
    
    local all_storage = EntityGetComponentIncludingDisabled(open_backpack_entity, "VariableStorageComponent") or {}
    
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "spell_data" then
            local new_data = bitser.dumps(open_backpack_spells)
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
    
    -- Center the panel
    local panel_x = (screen_w - panel_w) / 2
    local panel_y = (screen_h - panel_h) / 2
    
    -- Background panel
    GuiZSetForNextWidget(gui, -100)
    GuiImageNinePiece(gui, 1000, panel_x, panel_y, panel_w, panel_h, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Header: Title and close button
    local title = open_backpack_owner .. "'s Dropped Items (" .. #open_backpack_spells .. ")"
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
    
    -- Render 6x6 grid
    local slot_index = 1
    for row = 0, GRID_ROWS - 1 do
        for col = 0, GRID_COLS - 1 do
            local sx = grid_x + col * (SLOT_SIZE + SLOT_PADDING)
            local sy = grid_y + row * (SLOT_SIZE + SLOT_PADDING)
            
            local widget_id = 2000 + row * GRID_COLS + col
            
            -- Slot background (empty slot)
            GuiZSetForNextWidget(gui, -99)
            GuiImageNinePiece(gui, widget_id, sx, sy, SLOT_SIZE, SLOT_SIZE, 1,
                "data/ui_gfx/decorations/9piece1_gray.png", "data/ui_gfx/decorations/9piece1_gray.png")
            
            -- If there's a spell in this slot
            if slot_index <= #open_backpack_spells then
                local spell = open_backpack_spells[slot_index]
                
                -- Filled slot indicator (lighter background)
                GuiZSetForNextWidget(gui, -98)
                GuiImageNinePiece(gui, widget_id + 500, sx + 1, sy + 1, SLOT_SIZE - 2, SLOT_SIZE - 2, 1,
                    "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
                
                -- Spell icon (use a generic spell indicator)
                GuiZSetForNextWidget(gui, -97)
                GuiText(gui, sx + 6, sy + 5, tostring(slot_index))
                
                -- Invisible button for clicking
                GuiZSetForNextWidget(gui, -96)
                GuiOptionsAddForNextWidget(gui, 4)  -- ClickCaptured
                local clicked = GuiButton(gui, widget_id + 1000, sx, sy, "                    ")  -- Invisible button
                
                if clicked then
                    print("[Survival] Taking spell from slot " .. slot_index)
                    dropped_backpack.take_spell(slot_index)
                    return  -- Return to refresh UI
                end
                
                -- Tooltip on hover
                local _, _, hovered = GuiGetPreviousWidgetInfo(gui)
                if hovered then
                    local display_name = spell.item_name or ""
                    if display_name == "" then
                        -- Extract filename as fallback
                        display_name = string.match(spell.filename or "", "([^/]+)%.xml$") or "Spell"
                    end
                    GuiTooltip(gui, display_name, "Click to take")
                end
            end
            
            slot_index = slot_index + 1
        end
    end
    
    -- Footer: Take All button
    local footer_y = grid_y + grid_h + 5
    
    GuiZSetForNextWidget(gui, -101)
    if GuiButton(gui, 1002, panel_x + 10, footer_y, "[ Take All ]") then
        dropped_backpack.take_all()
        return
    end
    
    -- Spell count
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, panel_x + panel_w - 60, footer_y, #open_backpack_spells .. " items")
    
    -- Close on Escape key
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
        local bp = EntityLoad(
            "mods/quant.ew/files/system/survival/entities/dropped_backpack.xml",
            x, y
        )
        
        if bp and bp ~= 0 then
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
        end
        
        GamePrint(owner_name .. "'s dropped backpack appeared!")
    end
end

rpc.opts_reliable()
function rpc.spell_taken_from_dropped_backpack(backpack_id, slot_index)
    -- Another player took a spell, update local state if we have this dropped backpack open
    if open_backpack_entity == backpack_id and open_backpack_spells then
        table.remove(open_backpack_spells, slot_index)
        
        if #open_backpack_spells == 0 then
            dropped_backpack.close()
        end
    end
end

return dropped_backpack
