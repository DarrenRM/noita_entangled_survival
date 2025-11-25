-- Survival Mode System for Noita Entangled Worlds
-- This module adds survival game features:
-- 1. Kammi house as indestructible base with door
-- 2. Backpack death system (drop items, respawn at base)
-- 3. Placeable storage chests with spell inventory

local rpc = net.new_rpc_namespace()

local module = {}

-- Sub-modules (loaded after this file initializes)
local kammi_house = nil
local dropped_backpack = nil
local storage_chest = nil

-- Survival mode state
local survival_state = {
    house_placed = false,
    house_position = nil,  -- {x, y}
    spawn_point = nil,     -- {x, y} - where players respawn
    dropped_backpacks = {},  -- track active dropped backpacks
    chests = {},           -- track placed chests
}

-- Death/respawn state
local RESPAWN_DELAY = 5.0  -- Seconds to wait before respawning
local death_state = {
    is_dead = false,
    death_time = 0,
    death_location = nil,  -- {x, y}
    items_dropped = false,
}

-- ============================================================================
-- INITIALIZATION
-- ============================================================================

function module.on_late_init()
    -- Load sub-modules
    kammi_house = dofile_once("mods/quant.ew/files/system/survival/kammi_house.lua")
    dropped_backpack = dofile_once("mods/quant.ew/files/system/survival/dropped_backpack.lua")
    storage_chest = dofile_once("mods/quant.ew/files/system/survival/storage_chest.lua")
    
    print("[Survival] Survival mode initialized")
end

-- ============================================================================
-- PLAYER SPAWN HOOKS
-- ============================================================================

function module.on_local_player_spawn(my_player)
    print("[Survival] Player spawned, is_host: " .. tostring(ctx.is_host))
    
    -- Give host the Kammi item on first spawn
    if ctx.is_host and not GameHasFlagRun("survival_kammi_given") then
        GameAddFlagRun("survival_kammi_given")
        
        -- Give Kammi to host
        if kammi_house then
            kammi_house.give_to_player(my_player.entity)
            GamePrint("Survival Mode: You have the Kammi house item!")
        end
    end
    
    -- If house is already placed, set up respawn point
    if survival_state.house_placed and survival_state.spawn_point then
        print("[Survival] House already placed, spawn point set")
    end
end

-- ============================================================================
-- DEATH HANDLING
-- ============================================================================

-- Override the death behavior for survival mode
function module.handle_player_death(player_entity)
    if not EntityGetIsAlive(player_entity) then
        return false
    end
    
    local x, y = EntityGetTransform(player_entity)
    print("[Survival] Player died at " .. x .. ", " .. y)
    
    -- Only proceed if we have a spawn point (house placed)
    if not survival_state.spawn_point then
        GamePrint("No base! Place Kammi house to enable respawning.")
        return false  -- Let default death handling occur
    end
    
    -- If already dead (in delay), don't do anything
    if death_state.is_dead then
        return true
    end
    
    -- Create dropped backpack with player's spells at death location
    if dropped_backpack then
        dropped_backpack.create_at_death(ctx.my_player, x, y)
    end
    
    -- Drop wands on ground
    drop_wands_at_location(player_entity, x, y)
    
    -- Clear spell inventory (spells are in the backpack now)
    clear_spell_inventory(player_entity)
    
    -- Spawn ragdoll for visual feedback
    LoadRagdoll("mods/quant.ew/files/system/player/tmp/" .. ctx.my_id .. "_ragdoll.txt", x, y)
    
    -- Enter death state (wait for respawn)
    death_state.is_dead = true
    death_state.death_time = GameGetFrameNum()
    death_state.death_location = { x = x, y = y }
    death_state.last_seconds_left = nil
    
    -- 1. Make Invulnerable & Restore HP
    local damage_model = EntityGetFirstComponentIncludingDisabled(player_entity, "DamageModelComponent")
    if damage_model then
        local max_hp = ComponentGetValue2(damage_model, "max_hp")
        ComponentSetValue2(damage_model, "hp", max_hp) -- Restore HP so they don't die while waiting
        ComponentSetValue2(damage_model, "wait_for_kill_flag_on_death", true)
        -- Disable damage model completely to prevent environmental damage
        EntitySetComponentIsEnabled(player_entity, damage_model, false)
    end
    
    -- 2. Deselect active items (fixes stuck wands/potions)
    local inventory2 = EntityGetFirstComponentIncludingDisabled(player_entity, "Inventory2Component")
    if inventory2 then
        ComponentSetValue2(inventory2, "mActiveItem", 0)
        ComponentSetValue2(inventory2, "mActualActiveItem", 0)
    end
    
    print("[Survival] Disabling components...")
    
    -- 3. Hide Sprites (Recursively)
    set_sprite_visibility(player_entity, false)
    
    -- 4. Disable Controls
    local all_controls = EntityGetComponentIncludingDisabled(player_entity, "ControlsComponent") or {}
    for _, controls in ipairs(all_controls) do
        ComponentSetValue2(controls, "enabled", false)
    end
    
    -- 5. Disable Interaction/Hitbox
    local all_hitboxes = EntityGetComponentIncludingDisabled(player_entity, "HitboxComponent") or {}
    for _, hitbox in ipairs(all_hitboxes) do
        EntitySetComponentIsEnabled(player_entity, hitbox, false)
    end
    
    -- 6. Make enemies ignore player
    local all_genomes = EntityGetComponentIncludingDisabled(player_entity, "GenomeDataComponent") or {}
    for _, genome in ipairs(all_genomes) do
        EntitySetComponentIsEnabled(player_entity, genome, false)
    end
    
    print("[Survival] Entered death state.")
    GamePrint("You died! Respawning in " .. RESPAWN_DELAY .. " seconds...")
    
    return true  -- We handled the death
end

function module.respawn_player()
    local player_entity = ctx.my_player.entity
    if not player_entity or not EntityGetIsAlive(player_entity) then
        return
    end
    
    print("[Survival] Re-enabling components...")
    
    -- 1. Re-enable Sprites (Recursively)
    set_sprite_visibility(player_entity, true)
    
    -- 2. Re-enable Controls
    local all_controls = EntityGetComponentIncludingDisabled(player_entity, "ControlsComponent") or {}
    for _, controls in ipairs(all_controls) do
        ComponentSetValue2(controls, "enabled", true)
    end
    
    -- 3. Re-enable Hitbox
    local all_hitboxes = EntityGetComponentIncludingDisabled(player_entity, "HitboxComponent") or {}
    for _, hitbox in ipairs(all_hitboxes) do
        EntitySetComponentIsEnabled(player_entity, hitbox, true)
    end
    
    -- 4. Re-enable Genome
    local all_genomes = EntityGetComponentIncludingDisabled(player_entity, "GenomeDataComponent") or {}
    for _, genome in ipairs(all_genomes) do
        EntitySetComponentIsEnabled(player_entity, genome, true)
    end
    
    -- Reset velocity
    local char_comp = EntityGetFirstComponentIncludingDisabled(player_entity, "CharacterDataComponent")
    if char_comp then
         ComponentSetValue2(char_comp, "mVelocity", 0, 0)
    end
    
    -- Teleport to spawn point
    EntitySetTransform(player_entity, survival_state.spawn_point.x, survival_state.spawn_point.y)
    
    -- Restore health (50%) and re-enable damage model
    local damage_model = EntityGetFirstComponentIncludingDisabled(player_entity, "DamageModelComponent")
    if damage_model then
        EntitySetComponentIsEnabled(player_entity, damage_model, true)
        local max_hp = ComponentGetValue2(damage_model, "max_hp")
        ComponentSetValue2(damage_model, "hp", max_hp * 0.5)
        ComponentSetValue2(damage_model, "mInvincibilityFrames", 120) -- 2s spawn protection
    end
    
    -- Give starter wands and set active
    give_starter_loadout(player_entity)
    
    -- Cleanup effects (stains, temp entities like crowns/mushrooms)
    cleanup_player_entity(player_entity)
    
    -- Notify other players
    rpc.player_respawned(ctx.my_id, survival_state.spawn_point.x, survival_state.spawn_point.y)
    
    GamePrint("You respawned at base! Your items are at death location.")
    
    death_state.is_dead = false
end

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================

function cleanup_player_entity(player_entity)
    local children = EntityGetAllChildren(player_entity) or {}
    for _, child in ipairs(children) do
        -- Remove GameEffects and Lifetime components (temporary stuff)
        if not EntityHasTag(child, "perk_entity") then
            local com = EntityGetFirstComponentIncludingDisabled(child, "GameEffectComponent")
            local comt = EntityGetFirstComponentIncludingDisabled(child, "LifetimeComponent")
            if (com ~= nil and ComponentGetValue2(com, "frames") ~= -1) 
               or (comt ~= nil and ComponentGetValue2(comt, "lifetime") ~= -1) 
               or EntityHasTag(child, "projectile") 
            then
                EntityKill(child)
            end
        end
    end
    
    -- Clear stains/fire
    local damage_model = EntityGetFirstComponentIncludingDisabled(player_entity, "DamageModelComponent")
    if damage_model then
        ComponentSetValue2(damage_model, "mFireProbability", 0)
        ComponentSetValue2(damage_model, "mFireFramesLeft", 0)
        ComponentSetValue2(damage_model, "air_in_lungs", ComponentGetValue2(damage_model, "air_in_lungs_max"))
    end
end

function set_sprite_visibility(entity, visible)
    local sprites = EntityGetComponentIncludingDisabled(entity, "SpriteComponent") or {}
    for _, sprite in ipairs(sprites) do
        EntitySetComponentIsEnabled(entity, sprite, visible)
        -- Force update?
        if visible then EntityRefreshSprite(entity, sprite) end
        
        if not visible then
             print("[Survival] Hidden sprite on: " .. tostring(EntityGetName(entity)) .. " (" .. tostring(entity) .. ")")
        end
    end
    
    local children = EntityGetAllChildren(entity) or {}
    for _, child in ipairs(children) do
        set_sprite_visibility(child, visible)
    end
end

function drop_wands_at_location(player_entity, x, y)
    local children = EntityGetAllChildren(player_entity) or {}
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            local items = EntityGetAllChildren(child) or {}
            local offset = 0
            
            for _, item in ipairs(items) do
                -- Check if it's a wand
                local ability = EntityGetFirstComponentIncludingDisabled(item, "AbilityComponent")
                if ability and ComponentGetValue2(ability, "use_gun_script") then
                    -- Remove from inventory
                    EntityRemoveFromParent(item)
                    
                    -- Position near death location
                    local drop_x = x + (offset - 1) * 20
                    EntitySetTransform(item, drop_x, y - 10)
                    
                    -- Enable in world (Standard tags)
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_world", true)
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_hand", false)
                    EntitySetComponentsWithTagEnabled(item, "enabled_in_inventory", false)
                    
                    -- Explicitly enable physics and sprites (fix for invisible wands)
                    local physics = EntityGetFirstComponentIncludingDisabled(item, "PhysicsBodyComponent")
                    if physics then EntitySetComponentIsEnabled(item, physics, true) end
                    
                    local sprites = EntityGetComponentIncludingDisabled(item, "SpriteComponent") or {}
                    for _, sprite in ipairs(sprites) do
                        EntitySetComponentIsEnabled(item, sprite, true)
                    end
                    
                    offset = offset + 1
                end
            end
            break
        end
    end
end

function clear_spell_inventory(player_entity)
    local children = EntityGetAllChildren(player_entity) or {}
    
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_full" then
            local items = EntityGetAllChildren(child) or {}
            for _, item in ipairs(items) do
                EntityKill(item)
            end
            break
        end
    end
end

function give_starter_loadout(player_entity)
    local x, y = EntityGetTransform(player_entity)
    local wands = {
        "data/entities/items/starting_wand_rng.xml",
        "data/entities/items/starting_bomb_wand_rng.xml"
    }
    
    local first_wand = nil
    
    local children = EntityGetAllChildren(player_entity) or {}
    local inventory_quick = nil
    for _, child in ipairs(children) do
        if EntityGetName(child) == "inventory_quick" then
            inventory_quick = child
            break
        end
    end
    
    if inventory_quick then
        -- Find next available slot
        local next_slot = 0
        local items = EntityGetAllChildren(inventory_quick) or {}
        local used_slots = {}
        for _, item in ipairs(items) do
            local item_comp = EntityGetFirstComponentIncludingDisabled(item, "ItemComponent")
            if item_comp then
                local sx, sy = ComponentGetValue2(item_comp, "inventory_slot")
                used_slots[sx] = true
            end
        end
        
        for i, wand_path in ipairs(wands) do
            local wand = EntityLoad(wand_path, x, y)
            if wand and wand ~= 0 then
                EntityAddChild(inventory_quick, wand)
                
                -- Find free slot
                while used_slots[next_slot] do
                    next_slot = next_slot + 1
                end
                
                local item_comp = EntityGetFirstComponentIncludingDisabled(wand, "ItemComponent")
                if item_comp then
                    ComponentSetValue2(item_comp, "inventory_slot", next_slot, 0)
                    ComponentSetValue2(item_comp, "has_been_picked_by_player", true)
                    used_slots[next_slot] = true
                end
                
                EntitySetComponentsWithTagEnabled(wand, "enabled_in_world", false)
                EntitySetComponentsWithTagEnabled(wand, "enabled_in_hand", false)
                EntitySetComponentsWithTagEnabled(wand, "enabled_in_inventory", true)
                
                if i == 1 then first_wand = wand end
            end
        end
    end
    
    -- Set active item to first wand
    if first_wand then
        local inventory2 = EntityGetFirstComponentIncludingDisabled(player_entity, "Inventory2Component")
        if inventory2 then
            ComponentSetValue2(inventory2, "mActiveItem", first_wand)
            ComponentSetValue2(inventory2, "mActualActiveItem", first_wand)
        end
    end
end

-- ============================================================================
-- HOUSE MANAGEMENT
-- ============================================================================

function module.set_house_placed(x, y)
    survival_state.house_placed = true
    survival_state.house_position = { x = x, y = y }
    -- Spawn point is inside the house (offset from placement)
    survival_state.spawn_point = { x = x + 20, y = y + 10 }
    
    GameAddFlagRun("survival_house_placed")
    
    -- Sync to other players
    rpc.house_placed(x, y)
    
    print("[Survival] House placed at " .. x .. ", " .. y)
    GamePrint("Base established! You will respawn here on death.")
end

function module.get_spawn_point()
    return survival_state.spawn_point
end

function module.is_house_placed()
    return survival_state.house_placed
end

-- ============================================================================
-- WORLD UPDATE
-- ============================================================================

function module.on_world_update()
    -- Handle death delay and respawn
    if death_state.is_dead then
        local current_frame = GameGetFrameNum()
        local frames_passed = current_frame - death_state.death_time
        local frames_delay = RESPAWN_DELAY * 60
        
        -- Display countdown
        if frames_passed < frames_delay then
            local seconds_left = math.ceil((frames_delay - frames_passed) / 60)
            
            -- Only print when second changes
            if seconds_left ~= death_state.last_seconds_left then
                GamePrint("Respawning in " .. seconds_left .. "...")
                death_state.last_seconds_left = seconds_left
            end
            
            -- Keep player position at death location (prevent falling endlessly if physics glitch)
            if death_state.death_location then
                EntitySetTransform(ctx.my_player.entity, death_state.death_location.x, death_state.death_location.y)
            end
            
            return -- Skip other updates while dead
        else
            -- Time to respawn
            module.respawn_player()
            return
        end
    end

    -- Update kammi house (handles placement detection and E key entry/exit)
    if kammi_house then
        kammi_house.on_world_update()
        
        -- Sync spawn point from kammi_house
        local house_spawn = kammi_house.get_spawn_point()
        if house_spawn and not survival_state.house_placed then
            survival_state.house_placed = true
            survival_state.spawn_point = house_spawn
            GameAddFlagRun("survival_house_placed")
        end
    end
    
    -- Check for interaction key (E) near chests/dropped backpacks
    -- Note: Kammi house entry/exit is handled in kammi_house.on_world_update
    local interact_key = 18  -- E key
    
    if InputIsKeyJustDown(interact_key) then
        check_nearby_interactables()
    end
    
    -- Render open UI if any
    if storage_chest then
        storage_chest.render_ui()
    end
    
    if dropped_backpack then
        dropped_backpack.render_ui()
    end
end

function check_nearby_interactables()
    if ctx.my_player == nil or ctx.my_player.entity == nil then
        return
    end
    
    local x, y = EntityGetTransform(ctx.my_player.entity)
    local interact_radius = 30
    
    -- Check for storage chests
    local chests = EntityGetInRadiusWithTag(x, y, interact_radius, "survival_chest")
    if chests and #chests > 0 then
        if storage_chest then
            storage_chest.open(chests[1])
        end
        return
    end
    
    -- Check for dropped backpacks
    local dropped_backpacks = EntityGetInRadiusWithTag(x, y, interact_radius, "survival_dropped_backpack")
    if dropped_backpacks and #dropped_backpacks > 0 then
        if dropped_backpack then
            dropped_backpack.open(dropped_backpacks[1])
        end
        return
    end
end

-- ============================================================================
-- RPC FUNCTIONS (Network sync)
-- ============================================================================

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.house_placed(x, y)
    survival_state.house_placed = true
    survival_state.house_position = { x = x, y = y }
    survival_state.spawn_point = { x = x + 20, y = y + 10 }
    
    GameAddFlagRun("survival_house_placed")
    
    if ctx.rpc_peer_id ~= ctx.my_id then
        GamePrint("Base established by " .. (ctx.rpc_player_data.name or "host"))
    end
end

rpc.opts_reliable()
rpc.opts_everywhere()
function rpc.player_respawned(peer_id, x, y)
    if peer_id ~= ctx.my_id then
        local player_data = ctx.players[peer_id]
        if player_data then
            GamePrint((player_data.name or "Player") .. " respawned at base")
        end
    end
end

-- ============================================================================
-- CROSS-CALL REGISTRATION
-- ============================================================================

-- Allow other systems to check if survival mode should handle death
util.add_cross_call("survival_handle_death", function(player_entity)
    return module.handle_player_death(player_entity)
end)

-- Allow kammi_house to register house placement
util.add_cross_call("survival_house_placed", function(x, y)
    module.set_house_placed(x, y)
end)

-- Check if survival mode is active
util.add_cross_call("survival_is_active", function()
    return ctx.proxy_opt.survival_mode == true
end)

-- Open dropped backpack (from interaction script)
util.add_cross_call("survival_open_dropped_backpack", function(entity_id)
    if dropped_backpack then
        dropped_backpack.open(entity_id)
    end
end)

-- Open storage chest (from interaction script)
util.add_cross_call("survival_open_chest", function(entity_id)
    if storage_chest then
        storage_chest.open(entity_id)
    end
end)

-- Place storage chest (from throw script)
util.add_cross_call("survival_place_chest", function(x, y)
    if storage_chest then
        storage_chest.place_chest(x, y)
    end
end)

-- Place house (from kammi throw script)
util.add_cross_call("survival_place_house", function(x, y)
    if kammi_house then
        kammi_house.place_house(x, y)
    end
end)

return module

