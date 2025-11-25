-- Door Interaction Script
-- Called when player interacts with the house door

local entity_id = GetUpdatedEntityID()

function interacting(entity_who_interacted, entity_interacted, interactable_name)
    -- Call the survival system to toggle the door
    local toggle_fn = CrossCall("survival_door_interact")
    if toggle_fn then
        toggle_fn(entity_who_interacted, entity_id)
    else
        -- Fallback: toggle door state manually
        local all_storage = EntityGetComponentIncludingDisabled(entity_id, "VariableStorageComponent") or {}
        
        for _, comp in ipairs(all_storage) do
            local name = ComponentGetValue2(comp, "name")
            if name == "door_open" then
                local is_open = ComponentGetValue2(comp, "value_bool")
                ComponentSetValue2(comp, "value_bool", not is_open)
                
                local state_text = (not is_open) and "opened" or "closed"
                GamePrint("Door " .. state_text)
                break
            end
        end
    end
end

