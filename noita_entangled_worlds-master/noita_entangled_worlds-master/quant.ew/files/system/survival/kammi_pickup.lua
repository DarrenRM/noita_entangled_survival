-- Kammi Pickup/Use Script
-- Called when the Kammi item is used

local entity_id = GetUpdatedEntityID()

function item_pickup(entity_item, entity_pickupper, item_name)
    -- This is called when picked up, not when used
    -- The placement happens when the item creates the house
end

function throw_item(from_x, from_y, to_x, to_y)
    -- Get the throw target position
    local x, y = to_x, to_y
    
    -- Call the survival system to place the house
    local place_fn = CrossCall("survival_place_house")
    if place_fn then
        place_fn(x, y)
        GamePrint("Base placed!")
    else
        -- Fallback message
        GamePrint("House would be placed at " .. math.floor(x) .. ", " .. math.floor(y))
    end
    
    -- The original Kammi behavior will take over from here
end

