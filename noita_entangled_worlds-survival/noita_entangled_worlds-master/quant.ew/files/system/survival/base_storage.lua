-- Base Storage System for Survival Mode
-- Provides a shared inventory storage at the Kammi house base
-- Players can deposit items by dropping them in the blue zones (left/right wings)
-- Players can withdraw items via a 6x6 inventory UI

local rpc = net.new_rpc_namespace()

local base_storage = {}

-- Reference to kammi_house module (set by survival.lua)
local kammi_house = nil

function base_storage.set_kammi_house(kh)
    kammi_house = kh
end

-- Build spell lookup table (same approach as EZWand.lua)
local spell_lookup = {}
local function init_spell_lookup()
    if next(spell_lookup) then return end  -- Already initialized
    
    dofile_once("data/scripts/gun/gun_actions.lua")
    if actions then
        for i, action in ipairs(actions) do
            spell_lookup[action.id] = {
                icon = action.sprite,
                type = action.type,
                name = action.name,
            }
        end
        print("[Survival] Base storage: Spell lookup initialized with " .. #actions .. " spells")
    end
end

-- Storage state (persists per session, synced across players)
local storage_state = {
    items = {},  -- Array of {action_id, ui_sprite, item_type, filename}
    max_items = 36,  -- 6x6 grid
}

-- UI state
local ui_open = false
local gui = nil

-- Grid configuration (6x6)
local GRID_COLS = 6
local GRID_ROWS = 6
local SLOT_SIZE = 18
local SLOT_PADDING = 1

-- Deposit detection settings
local DEPOSIT_CHECK_INTERVAL = 30  -- Check every 30 frames (0.5 seconds)
local last_deposit_check = 0

-- ============================================================================
-- DEPOSIT SYSTEM (Detect items dropped in inventory zones)
-- ============================================================================

-- Debug flag (set to true to enable verbose logging)
local DEBUG_DEPOSITS = true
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
        else
            print("[Survival] DEBUG: zones.inventory_left = x:" .. zones.inventory_left.x_min .. " to " .. zones.inventory_left.x_max)
        end
    end
    
    if not house_pos or not zones then
        return
    end
    
    -- Define deposit area (combine both inventory zones)
    local deposit_zones = { zones.inventory_left, zones.inventory_right }
    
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

function base_storage.try_deposit_item(entity_id, house_pos, zones, item_type)
    if not EntityGetIsAlive(entity_id) then
        return false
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
    local display_name = item_data.action_id or item_data.item_name or "Item"
    if display_name:sub(1,1) == "$" then
        display_name = GameTextGetTranslatedOrNot(display_name)
    end
    GamePrint("Deposited: " .. display_name)
    
    print("[Survival] Deposited " .. item_type .. ": " .. (item_data.action_id or item_data.filename or "unknown"))
    
    -- Sync to other players
    rpc.item_deposited(item_data)
    
    return true
end

function base_storage.serialize_item(entity_id, item_type)
    local item_data = {
        item_type = item_type,
        action_id = "",
        ui_sprite = "",
        item_name = "",
        filename = "",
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
        item_data.filename = EntityGetFilename(entity_id) or ""
        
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
        -- Generic item
        item_data.filename = EntityGetFilename(entity_id) or ""
        
        local item_comp = EntityGetFirstComponentIncludingDisabled(entity_id, "ItemComponent")
        if item_comp then
            item_data.ui_sprite = ComponentGetValue2(item_comp, "ui_sprite") or ""
            item_data.item_name = ComponentGetValue2(item_comp, "item_name") or ""
        end
    end
    
    -- Validate - need at least action_id or filename
    if item_data.action_id == "" and item_data.filename == "" then
        return nil
    end
    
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
    
    local spawned_entity = nil
    
    if item_data.item_type == "spell" and item_data.action_id ~= "" then
        -- Spawn spell card
        spawned_entity = CreateItemActionEntity(item_data.action_id, x, y)
        
    elseif item_data.filename and item_data.filename ~= "" then
        -- Spawn from filename (wands, items)
        spawned_entity = EntityLoad(item_data.filename, x, y)
    end
    
    if spawned_entity and spawned_entity ~= 0 then
        -- For spells, add to inventory
        if item_data.item_type == "spell" then
            local children = EntityGetAllChildren(player_entity) or {}
            for _, child in ipairs(children) do
                if EntityGetName(child) == "inventory_full" then
                    EntityAddChild(child, spawned_entity)
                    
                    local item_comp = EntityGetFirstComponentIncludingDisabled(spawned_entity, "ItemComponent")
                    if item_comp then
                        local empty_slot = base_storage.find_empty_spell_slot(player_entity)
                        ComponentSetValue2(item_comp, "inventory_slot", empty_slot.x, empty_slot.y)
                        ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                    end
                    
                    EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_world", false)
                    EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_hand", false)
                    EntitySetComponentsWithTagEnabled(spawned_entity, "enabled_in_inventory", true)
                    break
                end
            end
        end
        -- Wands and items spawn at player position and can be picked up normally
        
        -- Remove from storage
        table.remove(storage_state.items, slot_index)
        
        -- Sync
        rpc.item_withdrawn(slot_index)
        
        -- Feedback
        local display_name = item_data.action_id or item_data.item_name or "Item"
        if display_name:sub(1,1) == "$" then
            display_name = GameTextGetTranslatedOrNot(display_name)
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

function base_storage.find_empty_spell_slot(player_entity)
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
-- UI SYSTEM
-- ============================================================================

function base_storage.open()
    if ui_open then
        return
    end
    
    print("[Survival] Opening base storage UI")
    ui_open = true
    
    if not gui then
        gui = GuiCreate()
    end
end

function base_storage.close()
    print("[Survival] Closing base storage UI")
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
    GuiZSetForNextWidget(gui, 20)
    GuiImageNinePiece(gui, 3000, panel_x, panel_y, panel_w, panel_h, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Header
    local item_count = #storage_state.items
    local title = "Base Storage (" .. item_count .. "/" .. storage_state.max_items .. ")"
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, panel_x + 10, panel_y + 5, title)
    
    -- Close button [X]
    GuiZSetForNextWidget(gui, -101)
    if GuiButton(gui, 3001, panel_x + panel_w - 20, panel_y + 5, "[X]") then
        base_storage.close()
        return
    end
    
    -- Grid area
    local grid_x = panel_x + 10
    local grid_y = panel_y + header_h
    
    -- Initialize spell lookup
    init_spell_lookup()
    
    -- Render 6x6 grid
    local slot_index = 1
    for row = 0, GRID_ROWS - 1 do
        for col = 0, GRID_COLS - 1 do
            local sx = grid_x + col * (SLOT_SIZE + SLOT_PADDING)
            local sy = grid_y + row * (SLOT_SIZE + SLOT_PADDING)
            
            local widget_id = 4000 + row * GRID_COLS + col
            
            if slot_index <= #storage_state.items then
                local item = storage_state.items[slot_index]
                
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
                    base_storage.take_item(slot_index)
                    return
                end
                
                -- Tooltip
                if hovered and item then
                    local display_name = item.action_id or item.item_name or "Item"
                    if item.action_id and item.action_id ~= "" and spell_lookup[item.action_id] then
                        local lookup_name = spell_lookup[item.action_id].name
                        if lookup_name and lookup_name ~= "" then
                            display_name = GameTextGetTranslatedOrNot(lookup_name)
                        end
                    elseif display_name:sub(1,1) == "$" then
                        display_name = GameTextGetTranslatedOrNot(display_name)
                    end
                    
                    local item_type_str = item.item_type or "item"
                    GuiTooltip(gui, display_name, "Click to withdraw (" .. item_type_str .. ")")
                end
            else
                -- Empty slot
                GuiImage(gui, widget_id, sx, sy, "data/ui_gfx/inventory/inventory_box.png", 1, 1, 1)
            end
            
            slot_index = slot_index + 1
        end
    end
    
    -- Footer
    local footer_y = grid_y + grid_h + 5
    
    if #storage_state.items > 0 then
        GuiZSetForNextWidget(gui, -101)
        if GuiButton(gui, 3002, panel_x + 10, footer_y, "[ Take All ]") then
            base_storage.take_all()
            return
        end
    end
    
    -- Help text
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, panel_x + panel_w - 90, footer_y, "Drop items to store")
    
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
function rpc.item_deposited(item_data)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player deposited an item
        if #storage_state.items < storage_state.max_items then
            table.insert(storage_state.items, item_data)
            GamePrint("Item deposited to base storage")
        end
    end
end

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.item_withdrawn(slot_index)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Another player withdrew an item
        if slot_index >= 1 and slot_index <= #storage_state.items then
            table.remove(storage_state.items, slot_index)
        end
    end
end

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.sync_storage(items_data)
    if ctx.rpc_peer_id ~= ctx.my_id then
        -- Sync full storage state from host
        storage_state.items = items_data or {}
        print("[Survival] Base storage synced: " .. #storage_state.items .. " items")
    end
end

-- ============================================================================
-- CROSS-CALL REGISTRATION
-- ============================================================================

util.add_cross_call("survival_open_base_storage", base_storage.open)
util.add_cross_call("survival_close_base_storage", base_storage.close)
util.add_cross_call("survival_is_base_storage_open", base_storage.is_open)

return base_storage

