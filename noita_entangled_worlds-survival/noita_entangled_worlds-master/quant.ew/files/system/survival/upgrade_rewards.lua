-- ============================================================================
-- UPGRADE REWARDS SYSTEM
-- ============================================================================
-- Handles the "Select One" UI when players click on unlocked upgrades
-- Each tier offers 3 choices (spells or perks)
-- After choosing, players can rebuy the same item for 100g
--
-- Flow:
-- 1. Player clicks unlocked upgrade in base_storage
-- 2. base_storage closes, this UI opens
-- 3. Player sees "Select One:" with 3 options
-- 4. Player picks one -> reward delivered -> UI closes
-- 5. Future clicks show chosen item with 100g rebuy option

dofile_once("data/scripts/gun/gun_actions.lua")
dofile_once("data/scripts/perks/perk_list.lua")

local inventory_util = dofile_once("mods/quant.ew/files/system/survival/inventory_util.lua")

local upgrade_rewards = {}

-- ============================================================================
-- REWARD DEFINITIONS
-- ============================================================================
-- Each tier has 3 reward options
-- type: "spell" or "perk"
-- id: Action ID for spells, Perk ID for perks

local TIER_REWARDS = {
    [1] = {  -- First Holy Mountain: "Digging Tool" upgrade
        title = "Digging Tool",
        options = {
            { type = "spell", id = "DIGGER", name = "Digging Bolt" },
            { type = "spell", id = "SLOW_BULLET", name = "Energy Orb" },
            { type = "spell", id = "BUCKSHOT", name = "Triplicate Bolt" },
        }
    },
    [2] = {  -- Second Holy Mountain: Homing Technology
        title = "Homing Technology",
        options = {
            { type = "spell", id = "HOMING_ROTATE", name = "Rotate Towards Foes" },
            { type = "spell", id = "HOMING_SHORT", name = "Short Range Homing" },
            { type = "spell", id = "HOMING_AREA", name = "Projectile Area Teleport" },
        }
    },
    [3] = {  -- Third Holy Mountain: Room Clearing
        title = "Room Clearing",
        options = {
            { type = "spell", id = "LASER_LUMINOUS_DRILL", name = "Luminous Drill with Timer" },
            { type = "spell", id = "LONG_DISTANCE_CAST", name = "Long Distance Cast" },
            { type = "spell", id = "DESTRUCTION", name = "Destruction" },
        }
    },
    [4] = {  -- Fourth Holy Mountain: Resistances
        title = "Resistances",
        options = {
            { type = "perk", id = "PROTECTION_FIRE", name = "Fire Immunity" },
            { type = "perk", id = "PROTECTION_RADIOACTIVITY", name = "Toxic Sludge Immunity" },
            { type = "perk", id = "PROTECTION_EXPLOSION", name = "Explosion Immunity" },
        }
    },
    [5] = {  -- Fifth Holy Mountain: Wand Building
        title = "Wand Building",
        options = {
            { type = "spell", id = "MANA_REDUCE", name = "Add Mana" },
            { type = "spell", id = "RECHARGE", name = "Reduce Recharge Time" },
            { type = "spell", id = "BLOODLUST", name = "Bloodlust" },
        }
    },
    [6] = {  -- Sixth Holy Mountain: Wand Upgrades
        title = "Wand Upgrades",
        options = {
            { type = "perk", id = "FASTER_WANDS", name = "Faster Wands" },
            { type = "perk", id = "EXTRA_SLOTS", name = "Extra Wand Capacity" },
            { type = "perk", id = "NO_MORE_KNOCKBACK", name = "No More Knockback" },
        }
    },
}

-- Rebuy cost after first choice
local REBUY_COST = 100

-- ============================================================================
-- STATE
-- ============================================================================

local state = {
    -- UI state
    is_open = false,
    current_tier = nil,
    
    -- Player's chosen rewards: { [tier] = { type = "spell"/"perk", id = "..." } }
    chosen_rewards = {},
    
    -- Hovered option for tooltip
    hovered_option = nil,
}

-- GUI instance
local gui = nil

-- Spell lookup (loaded once)
local spell_lookup = {}
local spell_lookup_initialized = false

-- ============================================================================
-- PERSISTENCE
-- ============================================================================

local function save_choices_to_globals()
    -- Serialize chosen_rewards to a string
    local parts = {}
    for tier, choice in pairs(state.chosen_rewards) do
        table.insert(parts, tier .. ":" .. choice.type .. ":" .. choice.id)
    end
    local serialized = table.concat(parts, ";")
    GlobalsSetValue("survival_upgrade_choices", serialized)
    print("[Survival] SAVED upgrade choices: " .. serialized)
end

local function load_choices_from_globals()
    local serialized = GlobalsGetValue("survival_upgrade_choices", "")
    state.chosen_rewards = {}
    
    print("[Survival] Loading upgrade choices, raw value: '" .. serialized .. "'")
    
    if serialized == "" then 
        print("[Survival] No saved upgrade choices found")
        return 
    end
    
    for entry in string.gmatch(serialized, "[^;]+") do
        local tier, type_str, id = string.match(entry, "(%d+):(%w+):(.+)")
        if tier and type_str and id then
            state.chosen_rewards[tonumber(tier)] = {
                type = type_str,
                id = id
            }
            print("[Survival] Loaded choice for tier " .. tier .. ": " .. type_str .. "/" .. id)
        end
    end
    
    local count = 0
    for _ in pairs(state.chosen_rewards) do count = count + 1 end
    print("[Survival] Loaded " .. count .. " upgrade choices total")
end

-- ============================================================================
-- SPELL LOOKUP
-- ============================================================================

local function init_spell_lookup()
    if spell_lookup_initialized then return end
    
    dofile_once("data/scripts/gun/gun_actions.lua")
    if actions then
        for _, action in ipairs(actions) do
            spell_lookup[action.id] = {
                icon = action.sprite,
                name = action.name,
                description = action.description or "",
                type = action.type,
                mana = action.mana or 0,
            }
        end
    end
    
    spell_lookup_initialized = true
    print("[Survival] Upgrade rewards: Spell lookup initialized")
end

-- Get spell info from lookup
local function get_spell_info(action_id)
    init_spell_lookup()
    return spell_lookup[action_id]
end

-- Get perk info from perk_list
local function get_perk_info(perk_id)
    dofile_once("data/scripts/perks/perk_list.lua")
    if perk_list then
        for _, perk in ipairs(perk_list) do
            if perk.id == perk_id then
                return perk
            end
        end
    end
    return nil
end

-- ============================================================================
-- REWARD DELIVERY
-- ============================================================================

-- Give a spell to the player
local function give_spell(action_id)
    local player = ctx.my_player.entity
    if not player or not EntityGetIsAlive(player) then
        GamePrint("Error: Player not found!")
        return false
    end
    
    local x, y = EntityGetTransform(player)
    
    -- Check if inventory has space
    if inventory_util.can_receive_spell(player) then
        -- Create spell entity
        local spell_entity = CreateItemActionEntity(action_id, x, y)
        if spell_entity and spell_entity ~= 0 then
            -- Find empty slot and add to inventory
            local slot = inventory_util.find_empty_spell_slot(player)
            if slot then
                local inv_full = inventory_util.get_spell_inventory(player)
                if inv_full then
                    -- Set slot position
                    local item_comp = EntityGetFirstComponentIncludingDisabled(spell_entity, "ItemComponent")
                    if item_comp then
                        ComponentSetValue2(item_comp, "inventory_slot", slot.x, slot.y)
                    end
                    
                    -- Disable world components and add to inventory
                    EntitySetComponentsWithTagEnabled(spell_entity, "enabled_in_world", false)
                    EntityAddChild(inv_full, spell_entity)
                    
                    local spell_info = get_spell_info(action_id)
                    local name = spell_info and GameTextGetTranslatedOrNot(spell_info.name) or action_id
                    GamePrint("Received: " .. name)
                    return true
                end
            end
        end
        GamePrint("Error creating spell!")
        return false
    else
        -- No inventory space - drop on ground
        local spell_entity = CreateItemActionEntity(action_id, x, y - 10)
        if spell_entity and spell_entity ~= 0 then
            local spell_info = get_spell_info(action_id)
            local name = spell_info and GameTextGetTranslatedOrNot(spell_info.name) or action_id
            GamePrint("Inventory full! " .. name .. " dropped on ground.")
            return true
        end
        GamePrint("Error creating spell!")
        return false
    end
end

-- Give a perk to the player
local function give_perk(perk_id)
    local player = ctx.my_player.entity
    if not player or not EntityGetIsAlive(player) then
        GamePrint("Error: Player not found!")
        return false
    end
    
    local x, y = EntityGetTransform(player)
    
    -- Spawn perk and immediately pick it up
    local perk_entity = perk_spawn(x, y - 8, perk_id)
    if perk_entity and perk_entity ~= 0 then
        perk_pickup(perk_entity, player, nil, true, false)
        
        local perk_info = get_perk_info(perk_id)
        local name = perk_info and GameTextGetTranslatedOrNot(perk_info.ui_name) or perk_id
        GamePrint("Received perk: " .. name)
        return true
    end
    
    GamePrint("Error giving perk!")
    return false
end

-- Deliver a reward based on type
local function deliver_reward(option)
    if option.type == "spell" then
        return give_spell(option.id)
    elseif option.type == "perk" then
        return give_perk(option.id)
    end
    return false
end

-- ============================================================================
-- PUBLIC API
-- ============================================================================

-- Check if player has already chosen for a tier
function upgrade_rewards.has_chosen(tier)
    return state.chosen_rewards[tier] ~= nil
end

-- Get the chosen reward for a tier
function upgrade_rewards.get_chosen(tier)
    return state.chosen_rewards[tier]
end

-- Get tier rewards definition
function upgrade_rewards.get_tier_rewards(tier)
    return TIER_REWARDS[tier]
end

-- Open the selection UI for a tier
function upgrade_rewards.open_selection(tier)
    if not TIER_REWARDS[tier] then
        print("[Survival] No rewards defined for tier " .. tier)
        return false
    end
    
    state.is_open = true
    state.current_tier = tier
    state.hovered_option = nil
    
    print("[Survival] Opening reward selection for tier " .. tier)
    return true
end

-- Close the selection UI
function upgrade_rewards.close()
    state.is_open = false
    state.current_tier = nil
    state.hovered_option = nil
end

-- Check if UI is open
function upgrade_rewards.is_open()
    return state.is_open
end

-- Handle rebuy of already chosen reward
function upgrade_rewards.rebuy(tier)
    local choice = state.chosen_rewards[tier]
    if not choice then
        GamePrint("No reward chosen for this tier!")
        return false
    end
    
    -- Check gold
    local player = ctx.my_player.entity
    local wallet = player and EntityGetFirstComponentIncludingDisabled(player, "WalletComponent")
    local gold = wallet and ComponentGetValue2(wallet, "money") or 0
    
    if gold < REBUY_COST then
        GamePrint("Not enough gold! Need " .. REBUY_COST .. "g")
        return false
    end
    
    -- Deduct gold
    ComponentSetValue2(wallet, "money", gold - REBUY_COST)
    
    -- Deliver reward
    local option = { type = choice.type, id = choice.id }
    return deliver_reward(option)
end

-- Initialize (load from persistence)
function upgrade_rewards.initialize()
    load_choices_from_globals()
end

-- ============================================================================
-- RENDERING
-- ============================================================================

function upgrade_rewards.render()
    if not state.is_open then return end
    
    if not gui then
        gui = GuiCreate()
    end
    GuiStartFrame(gui)
    
    local tier = state.current_tier
    local tier_data = TIER_REWARDS[tier]
    if not tier_data then
        upgrade_rewards.close()
        return
    end
    
    -- Screen dimensions
    local screen_w, screen_h = GuiGetScreenDimensions(gui)
    
    -- Panel dimensions (smaller since slots are inventory-sized)
    local panel_w = 140
    local panel_h = 75
    local panel_x = (screen_w - panel_w) / 2
    local panel_y = (screen_h - panel_h) / 2
    
    -- Background panel
    GuiZSetForNextWidget(gui, 10)
    GuiImageNinePiece(gui, 9000, panel_x, panel_y, panel_w, panel_h, 1,
        "data/ui_gfx/decorations/9piece0_gray.png", "data/ui_gfx/decorations/9piece0_gray.png")
    
    -- Title: "Select One:"
    local title = "Select One: " .. (tier_data.title or "")
    GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
    GuiZSetForNextWidget(gui, -101)
    local title_w, title_h = GuiGetTextDimensions(gui, title)
    GuiText(gui, panel_x + (panel_w - title_w) / 2, panel_y + 10, title)
    
    -- Options row - use same slot size as inventory (18px)
    local options = tier_data.options
    local slot_size = 18  -- Same as inventory SLOT_SIZE
    local slot_padding = 8
    local total_width = #options * slot_size + (#options - 1) * slot_padding
    local start_x = panel_x + (panel_w - total_width) / 2
    local slot_y = panel_y + 35
    
    state.hovered_option = nil
    
    for i, option in ipairs(options) do
        local slot_x = start_x + (i - 1) * (slot_size + slot_padding)
        local widget_id = 9100 + i
        
        -- Get icon
        local icon_path = "data/ui_gfx/gun_actions/unidentified.png"
        if option.type == "spell" then
            local info = get_spell_info(option.id)
            if info and info.icon then
                icon_path = info.icon
            end
        elseif option.type == "perk" then
            local info = get_perk_info(option.id)
            if info and info.perk_icon then
                icon_path = info.perk_icon
            end
        end
        
        -- Clickable slot (same style as inventory - full brightness, not greyed)
        local clicked = GuiImageButton(gui, widget_id, slot_x, slot_y, "", "data/ui_gfx/inventory/inventory_box.png")
        local _, _, hovered, bx, by, bw, bh = GuiGetPreviousWidgetInfo(gui)
        
        -- Icon (centered, full brightness)
        local icon_w, icon_h = GuiGetImageDimensions(gui, icon_path, 1)
        local icon_x = bx + (bw / 2) - (icon_w / 2)
        local icon_y = by + (bh / 2) - (icon_h / 2)
        GuiZSetForNextWidget(gui, -10)
        GuiImage(gui, widget_id + 100, icon_x, icon_y, icon_path, 1, 1, 1)
        
        -- Track hover
        if hovered then
            state.hovered_option = option
        end
        
        -- Handle click
        if clicked then
            -- Save choice
            state.chosen_rewards[tier] = {
                type = option.type,
                id = option.id
            }
            save_choices_to_globals()
            
            -- Deliver reward
            deliver_reward(option)
            
            -- Close UI
            upgrade_rewards.close()
            return
        end
    end
    
    -- Tooltip for hovered option
    if state.hovered_option then
        local opt = state.hovered_option
        local tooltip_x = panel_x + panel_w + 5
        local tooltip_y = panel_y
        
        GuiBeginAutoBox(gui)
        GuiLayoutBeginHorizontal(gui, tooltip_x, tooltip_y, true)
        GuiLayoutBeginVertical(gui, 0, 0)
        
        -- Name
        local name = opt.name or opt.id
        GuiColorSetForNextWidget(gui, 1, 1, 1, 1)
        GuiZSetForNextWidget(gui, -201)
        GuiText(gui, 0, 0, name:upper())
        
        -- Description
        local desc = ""
        if opt.type == "spell" then
            local info = get_spell_info(opt.id)
            if info then
                desc = GameTextGetTranslatedOrNot(info.description or "")
            end
        elseif opt.type == "perk" then
            local info = get_perk_info(opt.id)
            if info then
                desc = GameTextGetTranslatedOrNot(info.ui_description or "")
            end
        end
        
        if desc and desc ~= "" then
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, -4, " ")
            GuiColorSetForNextWidget(gui, 0.7, 0.7, 0.7, 1)
            GuiZSetForNextWidget(gui, -201)
            -- Wrap long descriptions
            local max_len = 35
            if #desc > max_len then
                local lines = {}
                local current = ""
                for word in desc:gmatch("%S+") do
                    if #current + #word + 1 > max_len then
                        table.insert(lines, current)
                        current = word
                    else
                        current = current == "" and word or (current .. " " .. word)
                    end
                end
                if current ~= "" then table.insert(lines, current) end
                
                for _, line in ipairs(lines) do
                    GuiZSetForNextWidget(gui, -201)
                    GuiText(gui, 0, 0, line)
                end
            else
                GuiText(gui, 0, 0, desc)
            end
        end
        
        -- Type indicator
        GuiZSetForNextWidget(gui, -201)
        GuiText(gui, 0, -4, " ")
        if opt.type == "spell" then
            GuiColorSetForNextWidget(gui, 0.5, 0.8, 1, 1)
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, 0, "[Spell]")
        else
            GuiColorSetForNextWidget(gui, 1, 0.8, 0.5, 1)
            GuiZSetForNextWidget(gui, -201)
            GuiText(gui, 0, 0, "[Perk]")
        end
        
        GuiLayoutEnd(gui)
        GuiLayoutEnd(gui)
        GuiZSetForNextWidget(gui, -200)
        GuiEndAutoBoxNinePiece(gui)
    end
    
    -- Close button [X]
    GuiZSetForNextWidget(gui, -101)
    if GuiButton(gui, 9999, panel_x + panel_w - 20, panel_y + 5, "[X]") then
        upgrade_rewards.close()
    end
    
    -- Instruction text
    GuiColorSetForNextWidget(gui, 0.6, 0.6, 0.6, 1)
    GuiZSetForNextWidget(gui, -101)
    local help_text = "Click to choose (permanent)"
    local help_w = GuiGetTextDimensions(gui, help_text)
    GuiText(gui, panel_x + (panel_w - help_w) / 2, panel_y + panel_h - 20, help_text)
end

return upgrade_rewards

