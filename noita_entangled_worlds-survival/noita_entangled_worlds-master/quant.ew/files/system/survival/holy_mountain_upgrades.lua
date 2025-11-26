-- Holy Mountain Upgrades System for Survival Mode
-- Spawns a Castle Statue in Holy Mountains that provides upgrade options
-- Similar to the base upgrades system but accessible in Holy Mountains
--
-- The statue is placed 380 pixels to the right of the left temple statue (temple_statue_01)
-- Detection works by scanning for temple_statue entities and spawning our statue nearby

local rpc = net.new_rpc_namespace()

local holy_mountain_upgrades = {}

-- Reference to other modules (set by survival.lua)
local kammi_house = nil

function holy_mountain_upgrades.set_kammi_house(kh)
    kammi_house = kh
end

-- GUI for interaction prompts and upgrade UI
local gui = nil

-- State tracking
local state = {
    -- Track which temple statues we've already processed (by entity ID)
    processed_statues = {},
    
    -- Track our spawned upgrade statues (by position key)
    spawned_upgrade_statues = {},
    
    -- Currently nearby upgrade statue (for interaction)
    nearby_statue = nil,
    nearby_statue_pos = nil,
    
    -- UI state
    show_prompt = false,
    ui_open = false,
}

-- Configuration
local STATUE_OFFSET_X = 380  -- Pixels to the right of left statue
local STATUE_OFFSET_Y = 0
local INTERACT_DISTANCE = 40
local INTERACT_COOLDOWN_FRAMES = 60
local SCAN_INTERVAL_FRAMES = 60  -- How often to scan for new temple statues

-- Track last interaction and scan frames
local last_interact_frame = 0
local last_scan_frame = 0

-- ============================================================================
-- UPGRADE DEFINITIONS (Similar to base_upgrades)
-- ============================================================================

local UPGRADES = {
    {
        id = "relocate_base",
        name = "Relocate Base",
        description = "Get another Kammi to place a new base location.",
        icon = "data/ui_gfx/items/safe_haven.png",
        cost = 0,  -- Gold cost (0 for now)
    },
    -- Future Holy Mountain specific upgrades can go here
}

local UPGRADE_COLS = 2
local UPGRADE_ROWS = 2

-- UI Constants
local SLOT_SIZE = 16
local SLOT_PADDING = 2

-- ============================================================================
-- STATUE DETECTION AND SPAWNING
-- ============================================================================

-- Generate a unique position key for tracking
local function get_position_key(x, y)
    -- Round to nearest 100 pixels to handle slight position variations
    local rx = math.floor(x / 100) * 100
    local ry = math.floor(y / 100) * 100
    return rx .. "_" .. ry
end

-- Scan the world for temple_statue_01 entities and spawn our upgrade statues nearby
local function scan_and_spawn_upgrade_statues()
    local current_frame = GameGetFrameNum()
    
    -- Only scan periodically to avoid performance issues
    if current_frame - last_scan_frame < SCAN_INTERVAL_FRAMES then
        return
    end
    last_scan_frame = current_frame
    
    -- Get all temple statue entities in the world
    -- temple_statue_01 is the LEFT statue in Holy Mountains
    local all_props = EntityGetWithTag("prop") or {}
    
    for _, entity in ipairs(all_props) do
        -- Skip if we've already processed this entity
        if state.processed_statues[entity] then
            goto continue
        end
        
        local filename = EntityGetFilename(entity)
        
        -- Only process temple_statue_01 (the left statue)
        if filename and string.find(filename, "temple_statue_01") then
            local sx, sy = EntityGetTransform(entity)
            if sx and sy then
                -- Mark as processed
                state.processed_statues[entity] = true
                
                -- Check if we already spawned an upgrade statue near this position
                local pos_key = get_position_key(sx, sy)
                if not state.spawned_upgrade_statues[pos_key] then
                    -- Spawn our upgrade statue to the right
                    local spawn_x = sx + STATUE_OFFSET_X
                    local spawn_y = sy + STATUE_OFFSET_Y
                    
                    local upgrade_statue = EntityLoad("data/entities/props/furniture_castle_statue.xml", spawn_x, spawn_y)
                    
                    if upgrade_statue and upgrade_statue ~= 0 then
                        -- Tag it so we can identify it
                        EntityAddTag(upgrade_statue, "survival_upgrade_statue")
                        
                        -- Track that we spawned here
                        state.spawned_upgrade_statues[pos_key] = {
                            entity = upgrade_statue,
                            x = spawn_x,
                            y = spawn_y,
                        }
                        
                        print("[Survival] Holy Mountain upgrade statue spawned at " .. spawn_x .. ", " .. spawn_y .. " (near temple statue at " .. sx .. ", " .. sy .. ")")
                    end
                end
            end
        end
        
        ::continue::
    end
end

-- Find the closest upgrade statue to the player
local function find_nearby_upgrade_statue()
    local player = ctx.my_player and ctx.my_player.entity
    if not player or not EntityGetIsAlive(player) then
        return nil, nil
    end
    
    local px, py = EntityGetTransform(player)
    if not px then return nil, nil end
    
    -- Check all our spawned upgrade statues
    local closest_statue = nil
    local closest_pos = nil
    local closest_dist = INTERACT_DISTANCE
    
    for pos_key, statue_data in pairs(state.spawned_upgrade_statues) do
        -- Verify the statue still exists
        if statue_data.entity and EntityGetIsAlive(statue_data.entity) then
            local dx = px - statue_data.x
            local dy = py - statue_data.y
            local dist = math.sqrt(dx * dx + dy * dy)
            
            if dist < closest_dist then
                closest_dist = dist
                closest_statue = statue_data.entity
                closest_pos = { x = statue_data.x, y = statue_data.y }
            end
        end
    end
    
    return closest_statue, closest_pos
end

-- ============================================================================
-- INTERACTION DETECTION
-- ============================================================================

local function check_proximity_and_prompt()
    state.show_prompt = false
    state.nearby_statue = nil
    state.nearby_statue_pos = nil
    
    -- Find closest upgrade statue
    local statue, pos = find_nearby_upgrade_statue()
    
    if statue and pos then
        state.nearby_statue = statue
        state.nearby_statue_pos = pos
        state.show_prompt = true
        return true
    end
    
    return false
end

-- ============================================================================
-- UPGRADE PURCHASE LOGIC
-- ============================================================================

local function purchase_upgrade(upgrade)
    if not upgrade then return false end
    
    print("[Survival] Holy Mountain: Purchasing upgrade: " .. upgrade.id)
    
    local player_entity = ctx.my_player.entity
    if not player_entity then return false end
    
    -- Check if player has enough gold
    if upgrade.cost > 0 then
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
    local success = execute_upgrade(upgrade.id)
    
    if success then
        -- Notify other players
        rpc.upgrade_purchased(upgrade.id)
    end
    
    return success
end

function execute_upgrade(upgrade_id)
    if upgrade_id == "relocate_base" then
        -- Give player a relocation Kammi
        local player_entity = ctx.my_player.entity
        if player_entity and kammi_house then
            kammi_house.give_to_player(player_entity, true)  -- true = is_relocation
            return true
        end
        return false
    end
    
    -- Add more upgrade handlers here
    print("[Survival] Unknown upgrade: " .. upgrade_id)
    return false
end

-- ============================================================================
-- UI RENDERING
-- ============================================================================

local function render_prompt()
    if not state.show_prompt or state.ui_open then
        return
    end
    
    if not gui then
        gui = GuiCreate()
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    local text = "[ E ] Upgrades"
    local text_w, text_h = GuiGetTextDimensions(gui, text)
    
    -- Center horizontally, position in lower third of screen
    local text_x = (screen_w - text_w) / 2
    local text_y = screen_h * 0.65
    
    -- Background
    GuiZSetForNextWidget(gui, 1)
    GuiImageNinePiece(gui, 8000, text_x - 5, text_y - 2, text_w + 10, text_h + 4, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Text
    GuiZSetForNextWidget(gui, 0)
    GuiText(gui, text_x, text_y, text)
end

local function render_upgrade_ui()
    if not state.ui_open then
        return
    end
    
    if not gui then
        gui = GuiCreate()
    end
    
    GuiStartFrame(gui)
    
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Calculate panel size
    local grid_w = UPGRADE_COLS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local grid_h = UPGRADE_ROWS * (SLOT_SIZE + SLOT_PADDING) + SLOT_PADDING
    local header_h = 18
    local footer_h = 18
    local panel_w = grid_w + 50  -- Extra width for title and close button
    local panel_h = header_h + grid_h + footer_h + 15
    
    -- Center the panel
    local panel_x = (screen_w - panel_w) / 2
    local panel_y = (screen_h - panel_h) / 2
    
    -- Background panel
    GuiZSetForNextWidget(gui, 20)
    GuiImageNinePiece(gui, 9000, panel_x, panel_y, panel_w, panel_h, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Title (shortened)
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, panel_x + 10, panel_y + 5, "Upgrades")
    
    -- Close button [X] - positioned with enough space from title
    GuiZSetForNextWidget(gui, -101)
    if GuiButton(gui, 9001, panel_x + panel_w - 18, panel_y + 5, "[X]") then
        state.ui_open = false
        return
    end
    
    -- Render upgrade grid
    local grid_x = panel_x + (panel_w - grid_w) / 2
    local grid_y = panel_y + header_h
    
    local hovered_upgrade = nil
    local upgrade_index = 0
    
    for row = 0, UPGRADE_ROWS - 1 do
        for col = 0, UPGRADE_COLS - 1 do
            local sx = grid_x + col * (SLOT_SIZE + SLOT_PADDING)
            local sy = grid_y + row * (SLOT_SIZE + SLOT_PADDING)
            
            local widget_id = 9100 + row * UPGRADE_COLS + col
            upgrade_index = upgrade_index + 1
            
            local upgrade = UPGRADES[upgrade_index]
            
            if upgrade then
                -- Clickable upgrade slot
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
                    purchase_upgrade(upgrade)
                    state.ui_open = false
                    return
                end
                
                if hovered then
                    hovered_upgrade = upgrade
                end
            else
                -- Empty/locked slot
                GuiZSetForNextWidget(gui, 10)
                GuiImage(gui, widget_id, sx, sy, "data/ui_gfx/inventory/inventory_box.png", 0.3, 1, 1)
            end
        end
    end
    
    -- Render tooltip for hovered upgrade
    if hovered_upgrade then
        local tooltip_x = panel_x + panel_w + 5
        local tooltip_y = panel_y
        
        GuiBeginAutoBox(gui)
        GuiLayoutBeginHorizontal(gui, tooltip_x, tooltip_y, true)
        GuiLayoutBeginVertical(gui, 0, 0)
        
        -- Upgrade name
        GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, 0, 0, hovered_upgrade.name:upper())
        
        -- Description
        if hovered_upgrade.description then
            GuiZSetForNextWidget(gui, -101)
            GuiText(gui, 0, -4, " ")
            GuiColorSetForNextWidget(gui, 0.7, 0.7, 0.7, 1)
            GuiZSetForNextWidget(gui, -101)
            GuiText(gui, 0, 0, hovered_upgrade.description)
        end
        
        -- Cost
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, 0, -4, " ")
        GuiColorSetForNextWidget(gui, 0.8, 0.8, 0.8, 1)
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, 0, 0, "Cost: " .. hovered_upgrade.cost .. "g")
        
        -- Click hint
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, 0, -4, " ")
        GuiColorSetForNextWidget(gui, 0.6, 0.6, 0.6, 1)
        GuiZSetForNextWidget(gui, -101)
        GuiText(gui, 0, 0, "Click to purchase")
        
        GuiLayoutEnd(gui)
        GuiLayoutEnd(gui)
        GuiZSetForNextWidget(gui, -100)
        GuiEndAutoBoxNinePiece(gui)
    end
    
    -- Footer
    local footer_y = grid_y + grid_h + 5
    GuiZSetForNextWidget(gui, -101)
    GuiText(gui, panel_x + 10, footer_y, "Click to buy")
    
    -- Close on Escape
    if InputIsKeyJustDown(41) then  -- Escape key
        state.ui_open = false
    end
end

-- ============================================================================
-- PUBLIC API
-- ============================================================================

function holy_mountain_upgrades.open()
    state.ui_open = true
    print("[Survival] Opening Holy Mountain upgrades UI")
end

function holy_mountain_upgrades.close()
    state.ui_open = false
end

function holy_mountain_upgrades.is_open()
    return state.ui_open
end

-- Check for interaction (E key press near statue)
function holy_mountain_upgrades.check_interaction()
    if state.ui_open then
        return false
    end
    
    if not state.show_prompt then
        return false
    end
    
    local current_frame = GameGetFrameNum()
    if current_frame - last_interact_frame < INTERACT_COOLDOWN_FRAMES then
        return false
    end
    
    -- Check E key
    local e_pressed = InputIsKeyJustDown(18)
    
    if not e_pressed and ctx.my_player and ctx.my_player.entity then
        local controls = EntityGetFirstComponentIncludingDisabled(ctx.my_player.entity, "ControlsComponent")
        if controls then
            e_pressed = ComponentGetValue2(controls, "mButtonDownInteract")
        end
    end
    
    if e_pressed then
        last_interact_frame = current_frame
        holy_mountain_upgrades.open()
        return true
    end
    
    return false
end

-- Main update function (called from survival.lua on_world_update)
function holy_mountain_upgrades.on_world_update()
    -- Scan for temple statues and spawn upgrade statues near them
    -- This works regardless of how the player entered the Holy Mountain
    scan_and_spawn_upgrade_statues()
    
    -- Check proximity to any upgrade statue for prompt
    check_proximity_and_prompt()
    
    -- Check for interaction
    holy_mountain_upgrades.check_interaction()
end

-- Render function (called from survival.lua on_world_update)
function holy_mountain_upgrades.render()
    render_prompt()
    render_upgrade_ui()
end

-- ============================================================================
-- RPC FUNCTIONS
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.upgrade_purchased(upgrade_id)
    if ctx.rpc_peer_id ~= ctx.my_id then
        local player_data = ctx.players[ctx.rpc_peer_id]
        local player_name = player_data and player_data.name or "Player"
        
        local upgrade_name = upgrade_id
        for _, upgrade in ipairs(UPGRADES) do
            if upgrade.id == upgrade_id then
                upgrade_name = upgrade.name
                break
            end
        end
        
        GamePrint(player_name .. " purchased: " .. upgrade_name .. " (Holy Mountain)")
    end
end

return holy_mountain_upgrades

