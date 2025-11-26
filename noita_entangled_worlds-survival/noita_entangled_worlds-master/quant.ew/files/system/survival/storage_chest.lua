-- Storage Chest System for Survival Mode
-- Allows players to place chests to store spells
-- Chests have a 6x6 grid inventory that persists
--
-- STATUS: NOT YET IMPLEMENTED
-- This is a placeholder module. The storage chest feature is planned but not complete.
-- Currently only the base_storage (inside the Kammi house) is functional.

local bitser = dofile_once("mods/quant.ew/files/lib/bitser.lua")
local rpc = net.new_rpc_namespace()

local chest_module = {}

-- Currently open chest
local open_chest = nil
local open_chest_contents = nil  -- Array of spell data, indexed by slot

-- GUI
local gui = nil

-- Grid configuration
local GRID_COLS = 6
local GRID_ROWS = 6
local SLOT_SIZE = 20
local SLOT_PADDING = 2
local TOTAL_SLOTS = GRID_COLS * GRID_ROWS

-- Chest registry (for network sync)
local chest_registry = {}
local next_chest_id = 1

-- ============================================================================
-- CHEST CREATION
-- ============================================================================

function chest_module.give_chest_item(player_entity)
    local x, y = EntityGetTransform(player_entity)
    
    -- Create chest item entity
    local chest_item = EntityLoad(
        "mods/quant.ew/files/system/survival/entities/chest_item.xml",
        x, y
    )
    
    if not chest_item or chest_item == 0 then
        -- Fallback: create manually
        chest_item = EntityCreateNew("survival_chest_item")
        EntitySetTransform(chest_item, x, y)
        
        EntityAddComponent2(chest_item, "SpriteComponent", {
            _tags = "enabled_in_hand,enabled_in_inventory",
            image_file = "data/buildings_gfx/chest_random.png",
            z_index = 1,
        })
        
        EntityAddComponent2(chest_item, "ItemComponent", {
            item_name = "$survival_chest",
            ui_sprite = "data/buildings_gfx/chest_random.png",
        })
        
        EntityAddComponent2(chest_item, "LuaComponent", {
            script_throw_item = "mods/quant.ew/files/system/survival/chest_place.lua",
        })
    end
    
    EntityAddTag(chest_item, "survival_chest_item")
    
    -- Add to player inventory
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            EntityAddChild(child, chest_item)
            
            local item_comp = EntityGetFirstComponentIncludingDisabled(chest_item, "ItemComponent")
            if item_comp then
                ComponentSetValue2(item_comp, "inventory_slot", 4, 0)  -- Slot 5
                ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
            end
            
            EntitySetComponentsWithTagEnabled(chest_item, "enabled_in_world", false)
            EntitySetComponentsWithTagEnabled(chest_item, "enabled_in_hand", false)
            EntitySetComponentsWithTagEnabled(chest_item, "enabled_in_inventory", true)
            
            break
        end
    end
    
    GamePrint("Storage chest item received!")
    return chest_item
end

function chest_module.place_chest(x, y)
    print("[Survival Chest] Placing chest at " .. x .. ", " .. y)
    
    -- Create chest entity
    local chest_entity = EntityLoad(
        "mods/quant.ew/files/system/survival/entities/storage_chest.xml",
        x, y
    )
    
    if not chest_entity or chest_entity == 0 then
        -- Fallback: create manually
        chest_entity = EntityCreateNew("survival_chest")
        EntitySetTransform(chest_entity, x, y)
        
        EntityAddComponent2(chest_entity, "SpriteComponent", {
            image_file = "data/buildings_gfx/chest_random.png",
            z_index = 5,
        })
        
        EntityAddComponent2(chest_entity, "InteractableComponent", {
            name = "survival_chest",
            ui_text = "$survival_open_chest",
            radius = 25,
        })
    end
    
    EntityAddTag(chest_entity, "survival_chest")
    
    -- Initialize empty contents
    local empty_contents = {}
    for i = 1, TOTAL_SLOTS do
        empty_contents[i] = nil
    end
    
    EntityAddComponent2(chest_entity, "VariableStorageComponent", {
        name = "chest_contents",
        value_string = bitser.dumps(empty_contents),
    })
    
    -- Assign network ID
    local chest_id = next_chest_id
    next_chest_id = next_chest_id + 1
    
    EntityAddComponent2(chest_entity, "VariableStorageComponent", {
        name = "chest_id",
        value_int = chest_id,
    })
    
    chest_registry[chest_id] = chest_entity
    
    -- Add interaction script
    EntityAddComponent2(chest_entity, "LuaComponent", {
        script_interacting = "mods/quant.ew/files/system/survival/chest_interact.lua",
    })
    
    -- Notify network
    rpc.chest_placed(x, y, chest_id)
    
    GamePrint("Storage chest placed!")
    return chest_entity
end

-- ============================================================================
-- CHEST INTERACTION
-- ============================================================================

function chest_module.open(chest_entity)
    if not chest_entity or not EntityGetIsAlive(chest_entity) then
        return
    end
    
    print("[Survival Chest] Opening chest")
    
    -- Get chest contents
    local all_storage = EntityGetComponentIncludingDisabled(chest_entity, "VariableStorageComponent") or {}
    local contents_string = nil
    
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "chest_contents" then
            contents_string = ComponentGetValue2(comp, "value_string")
            break
        end
    end
    
    if not contents_string then
        contents_string = bitser.dumps({})
    end
    
    local success, contents = pcall(function()
        return bitser.loads(contents_string)
    end)
    
    if not success then
        contents = {}
    end
    
    -- Ensure contents array is proper size
    while #contents < TOTAL_SLOTS do
        table.insert(contents, nil)
    end
    
    open_chest = chest_entity
    open_chest_contents = contents
    
    -- Create GUI if needed
    if not gui then
        gui = GuiCreate()
    end
    
    GamePrint("Chest opened")
end

function chest_module.close()
    -- Save contents before closing
    if open_chest and EntityGetIsAlive(open_chest) then
        save_chest_contents()
    end
    
    open_chest = nil
    open_chest_contents = nil
end

function chest_module.is_open()
    return open_chest ~= nil
end

function save_chest_contents()
    if not open_chest or not open_chest_contents then
        return
    end
    
    local all_storage = EntityGetComponentIncludingDisabled(open_chest, "VariableStorageComponent") or {}
    
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "chest_contents" then
            local data = bitser.dumps(open_chest_contents)
            ComponentSetValue2(comp, "value_string", data)
            
            -- Get chest ID and sync
            local chest_id = get_chest_id(open_chest)
            if chest_id then
                rpc.chest_contents_updated(chest_id, data)
            end
            break
        end
    end
end

function get_chest_id(chest_entity)
    local all_storage = EntityGetComponentIncludingDisabled(chest_entity, "VariableStorageComponent") or {}
    
    for _, comp in ipairs(all_storage) do
        local name = ComponentGetValue2(comp, "name")
        if name == "chest_id" then
            return ComponentGetValue2(comp, "value_int")
        end
    end
    
    return nil
end

-- ============================================================================
-- SPELL MANAGEMENT
-- ============================================================================

function chest_module.put_spell_in_slot(slot_index, spell_entity)
    if not open_chest or not open_chest_contents then
        return false
    end
    
    if slot_index < 1 or slot_index > TOTAL_SLOTS then
        return false
    end
    
    -- Check if slot is occupied
    if open_chest_contents[slot_index] then
        GamePrint("Slot is occupied!")
        return false
    end
    
    -- Serialize the spell
    local spell_data = {
        serialized = util.serialize_entity(spell_entity),
        filename = EntityGetFilename(spell_entity),
    }
    
    -- Remove from player inventory
    EntityKill(spell_entity)
    
    -- Store in chest
    open_chest_contents[slot_index] = spell_data
    
    -- Save
    save_chest_contents()
    
    GamePrint("Spell stored in chest")
    return true
end

function chest_module.take_spell_from_slot(slot_index)
    if not open_chest or not open_chest_contents then
        return false
    end
    
    if slot_index < 1 or slot_index > TOTAL_SLOTS then
        return false
    end
    
    local spell_data = open_chest_contents[slot_index]
    if not spell_data then
        return false
    end
    
    local player_entity = ctx.my_player.entity
    local x, y = EntityGetTransform(player_entity)
    
    -- Deserialize the spell
    local spell_entity = util.deserialize_entity(spell_data.serialized, x, y)
    
    if spell_entity and spell_entity ~= 0 then
        -- Add to player's spell inventory
        local children = EntityGetAllChildren(player_entity) or {}
        for _, child in ipairs(children) do
            if EntityGetName(child) == "inventory_full" then
                EntityAddChild(child, spell_entity)
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(spell_entity, "ItemComponent")
                if item_comp then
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
        
        -- Remove from chest
        open_chest_contents[slot_index] = nil
        
        -- Save
        save_chest_contents()
        
        GamePrint("Spell taken from chest")
        return true
    end
    
    return false
end

function find_empty_spell_slot(player_entity)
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
    
    for y = 0, 3 do
        for x = 0, 15 do
            if not used_slots[y * 16 + x] then
                return { x = x, y = y }
            end
        end
    end
    
    return { x = 0, y = 0 }
end

-- ============================================================================
-- UI RENDERING
-- ============================================================================

function chest_module.render_ui()
    if not open_chest or not open_chest_contents or not gui then
        return
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Calculate panel position (centered)
    local panel_w = GRID_COLS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local panel_h = GRID_ROWS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING + 30
    local panel_x = (screen_w - panel_w) / 2
    local panel_y = (screen_h - panel_h) / 2
    
    -- Background
    GuiZSetForNextWidget(gui, -100)
    GuiImageNinePiece(gui, 5000, panel_x - 5, panel_y - 5, panel_w + 10, panel_h + 10, 1,
        "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Title
    GuiText(gui, panel_x + 5, panel_y + 5, "Storage Chest (6x6)")
    
    -- Close button
    if GuiButton(gui, 5001, panel_x + panel_w - 15, panel_y + 5, "[X]") then
        chest_module.close()
        return
    end
    
    -- Render spell slots
    local slot_y_start = panel_y + 25
    
    for row = 0, GRID_ROWS - 1 do
        for col = 0, GRID_COLS - 1 do
            local slot_index = row * GRID_COLS + col + 1
            local slot_x = panel_x + SLOT_PADDING + col * (SLOT_SIZE + SLOT_PADDING)
            local slot_y = slot_y_start + row * (SLOT_SIZE + SLOT_PADDING)
            
            local widget_id = 6000 + slot_index
            
            -- Slot background
            GuiZSetForNextWidget(gui, -99)
            local bg_image = "data/ui_gfx/decorations/9piece1_gray.png"
            if open_chest_contents[slot_index] then
                bg_image = "data/ui_gfx/decorations/9piece1_blue.png"
            end
            GuiImageNinePiece(gui, widget_id, slot_x, slot_y, SLOT_SIZE, SLOT_SIZE, 1, bg_image)
            
            -- Spell in slot
            if open_chest_contents[slot_index] then
                local spell = open_chest_contents[slot_index]
                
                -- Spell indicator
                GuiZSetForNextWidget(gui, -98)
                GuiImage(gui, widget_id + 1000, slot_x + 2, slot_y + 2,
                    "data/ui_gfx/inventory/item_bg_yellow.png", 1, 0.8, 0)
            end
            
            -- Click handler
            GuiOptionsAddForNextWidget(gui, 4)  -- GUI_OPTION.ClickCaptured
            local clicked, right_clicked = GuiButton(gui, widget_id + 2000, slot_x, slot_y, "")
            
            if clicked then
                if open_chest_contents[slot_index] then
                    -- Take spell from chest
                    chest_module.take_spell_from_slot(slot_index)
                else
                    -- Try to put selected spell in chest
                    -- This would need drag-and-drop support
                    -- For now, show a message
                    GamePrint("Drag spells from inventory to store")
                end
            end
            
            -- Tooltip
            local _, _, hovered = GuiGetPreviousWidgetInfo(gui)
            if hovered and open_chest_contents[slot_index] then
                local spell = open_chest_contents[slot_index]
                local name = spell.filename or "Unknown"
                name = string.match(name, "([^/]+)%.xml$") or name
                GuiTooltip(gui, name, "Click to take")
            end
        end
    end
    
    -- Instructions
    GuiText(gui, panel_x + 5, panel_y + panel_h - 15, "Click spell to take, [X] to close")
    
    -- Close on Escape
    if InputIsKeyJustDown(41) then  -- Escape
        chest_module.close()
    end
end

-- ============================================================================
-- RPC FUNCTIONS
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.chest_placed(x, y, chest_id)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player placed a chest
        local chest_entity = EntityCreateNew("survival_chest_remote")
        EntitySetTransform(chest_entity, x, y)
        EntityAddTag(chest_entity, "survival_chest")
        
        EntityAddComponent2(chest_entity, "SpriteComponent", {
            image_file = "data/buildings_gfx/chest_random.png",
            z_index = 5,
        })
        
        EntityAddComponent2(chest_entity, "InteractableComponent", {
            name = "survival_chest",
            ui_text = "$survival_open_chest",
            radius = 25,
        })
        
        local empty_contents = {}
        for i = 1, TOTAL_SLOTS do
            empty_contents[i] = nil
        end
        
        EntityAddComponent2(chest_entity, "VariableStorageComponent", {
            name = "chest_contents",
            value_string = bitser.dumps(empty_contents),
        })
        
        EntityAddComponent2(chest_entity, "VariableStorageComponent", {
            name = "chest_id",
            value_int = chest_id,
        })
        
        chest_registry[chest_id] = chest_entity
        
        GamePrint("Storage chest placed by " .. (ctx.rpc_player_data.name or "player"))
    end
end

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.chest_contents_updated(chest_id, contents_data)
    local chest_entity = chest_registry[chest_id]
    
    if chest_entity and EntityGetIsAlive(chest_entity) then
        local all_storage = EntityGetComponentIncludingDisabled(chest_entity, "VariableStorageComponent") or {}
        
        for _, comp in ipairs(all_storage) do
            local name = ComponentGetValue2(comp, "name")
            if name == "chest_contents" then
                ComponentSetValue2(comp, "value_string", contents_data)
                break
            end
        end
        
        -- Update local view if this chest is open
        if open_chest == chest_entity then
            local success, contents = pcall(function()
                return bitser.loads(contents_data)
            end)
            if success then
                open_chest_contents = contents
            end
        end
    end
end

return chest_module

