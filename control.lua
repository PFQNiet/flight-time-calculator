---@param seconds number
---@return string
local function formatTime(seconds)
	local hours = math.floor(seconds / 3600)
	local minutes = math.floor((seconds % 3600) / 60)
	local secs = math.floor(seconds % 60)
	if hours > 0 then
		return string.format("%dh %02dm %02ds", hours, minutes, secs)
	elseif minutes > 0 then
		return string.format("%dm %02ds", minutes, secs)
	else
		return string.format("%ds", secs)
	end
end

---@class PlatformTileIndex
---@field x table<integer, integer[]>
---@field y table<integer, integer[]>

---@param box PlatformTileIndex
---@param tiles LuaTile[]
local function addTilesToBox(box, tiles)
	for _,tile in pairs(tiles) do
		local position = tile.position
		local x = position.x or position[1] or 0
		local y = position.y or position[2] or 0
		if box.x[x] == nil then box.x[x] = {} end
		table.insert(box.x[x], y)
		if box.y[y] == nil then box.y[y] = {} end
		table.insert(box.y[y], x)
	end
end

---@param box PlatformTileIndex
---@param tiles LuaTile[]
local function removeTilesFromBox(box, tiles)
	for _,tile in pairs(tiles) do
		local position = tile.position
		local x = position.x or position[1] or 0
		local y = position.y or position[2] or 0
		if box.x[x] ~= nil then
			local list = box.x[x]
			for i=#list,1,-1 do
				if list[i] == y then
					table.remove(list, i)
					break
				end
			end
			if #list == 0 then box.x[x] = nil end
		end
		if box.y[y] ~= nil then
			local list = box.y[y]
			for i=#list,1,-1 do
				if list[i] == x then
					table.remove(list, i)
					break
				end
			end
			if #list == 0 then box.y[y] = nil end
		end
	end
end

---@param platform LuaSpacePlatform
---@return PlatformTileIndex
local function measureSpacePlatform(platform)
	local box = {
		x = {},
		y = {}
	}
	local tiles = platform.surface.find_tiles_filtered{has_hidden_tile=true}
	addTilesToBox(box, tiles)
	return box
end

---@param tiles PlatformTileIndex
---@return BoundingBox
local function getBoundingBox(tiles)
	local box = {{math.huge,math.huge},{-math.huge,-math.huge}}
	for x in pairs(tiles.x) do
		if x < box[1][1] then box[1][1] = x end
		if x >= box[2][1] then box[2][1] = x+1 end
	end
	for y in pairs(tiles.y) do
		if y < box[1][2] then box[1][2] = y end
		if y >= box[2][2] then box[2][2] = y+1 end
	end
	return box
end

---@param platform LuaSpacePlatform
local function getPlatformDimensions(platform)
	local tiles = storage.platform_tiles[platform.index] or measureSpacePlatform(platform)
	local box = getBoundingBox(tiles)
	return {
		width = box[2][1] - box[1][1],
		height = box[2][2] - box[1][2]
	}
end

---@param platform LuaSpacePlatform
---@return table<string,integer>
local function getPlatformThrusters(platform)
	local thrusters = platform.surface.find_entities_filtered{type='thruster'}
	local thrust_by_type = {}
	for _,thruster in pairs(thrusters) do
		local name = thruster.name
		thrust_by_type[name] = (thrust_by_type[name] or 0) + 1
	end
	return thrust_by_type
end

---@param thrust_by_type table<string,number>
---@param fuel_ratio number
---@return number
---@return table<string,number>
local function evaluateThrustForFuel(thrust_by_type, fuel_ratio)
	local total_thrust = 0
	local fuel_usage = {}
	for name,count in pairs(thrust_by_type) do
		local prototype = prototypes.entity[name]
		local fluidbox = prototype.fluidbox_prototypes
		local min = prototype.min_performance or {fluid_volume=0, fluid_usage=0, effectivity=0}
		local max = prototype.max_performance or {fluid_volume=1, fluid_usage=1, effectivity=1}
		local fuel = fluidbox[1].filter or {name='air',fuel_value=0}
		local oxidizer = fluidbox[2].filter or {name='air',fuel_value=0}
		local min_fluid = min.fluid_volume
		local max_fluid = max.fluid_volume
		local t
		if fuel_ratio <= min_fluid then
			t = 0
		elseif fuel_ratio >= max_fluid then
			t = 1
		else
			t = (fuel_ratio - min_fluid) / (max_fluid - min_fluid)
		end
		local fluid_usage = (min.fluid_usage * (1-t) + max.fluid_usage * t) * count
		local effectivity = min.effectivity * (1-t) + max.effectivity * t
		total_thrust = total_thrust + (fuel.fuel_value + oxidizer.fuel_value) * fluid_usage * effectivity
		fuel_usage[fuel.name] = (fuel_usage[fuel.name] or 0) + fluid_usage
		fuel_usage[oxidizer.name] = (fuel_usage[oxidizer.name] or 0) + fluid_usage
	end
	return total_thrust, fuel_usage
end

---@param planet LuaSpaceLocationPrototype
local function getPlanetGravity(planet)
	return tonumber(prototypes.mod_data['ftc-gravity'].get(planet.name) or 0)
end

---@param origin LuaSpaceLocationPrototype
---@return table<string,LuaSpaceLocationPrototype>
local function getConnectionsForLocation(origin)
	local targets = {}
	for _,connection in pairs(prototypes.space_connection) do
		if connection.from.name == origin.name then
			targets[connection.to.name] = connection.to
		end
		if connection.to.name == origin.name then
			targets[connection.from.name] = connection.from
		end
	end
	return targets
end

---@param origin LuaSpaceLocationPrototype
---@param destination LuaSpaceLocationPrototype
---@return LuaSpaceConnectionPrototype?
local function findSpaceRoute(origin, destination)
	for _,connection in pairs(prototypes.space_connection) do
		if connection.from.name == origin.name and connection.to.name == destination.name then
			return connection
		end
		if connection.to.name == origin.name and connection.from.name == destination.name then
			return connection
		end
	end
end

---@param origin LuaSpaceLocationPrototype
---@param destination LuaSpaceLocationPrototype
---@param width integer
---@param height integer
---@param weight integer
---@param thrusters table<string,number>
---@param fuel_ratio number
---@return MapTick time in ticks
---@return string? error
local function calculateTravelTime(origin, destination, width, height, weight, thrusters, fuel_ratio)
	local gravity_origin = getPlanetGravity(origin)
	local gravity_destination = getPlanetGravity(destination)
	local route = findSpaceRoute(origin, destination)
	if route == nil then return 0, "No route" end
	local distance = route.length

	local thrust = evaluateThrustForFuel(thrusters, fuel_ratio)

	local travelled = 0
	local speed = 0
	local expression = tostring(prototypes.utility_constants.space_platform_acceleration_expression)
	for tick = 1,1e5,1 do
		local gravity = (travelled < distance / 2 and -gravity_origin or gravity_destination) / 60
		local acceleration = helpers.evaluate_expression(expression, {
			speed = speed - gravity,
			thrust = thrust,
			weight = weight,
			width = width,
			height = height
		})
		speed = speed + acceleration
		if speed < 0 then
			return 0, "Not enough thrust"
		end
		travelled = travelled + speed
		if travelled > distance then
			return tick
		end
	end
	return 0, "Operation timed out"
end

local function debugPrintPlatforms()
	for _,surface in pairs(game.surfaces) do
		local platform = surface.platform
		if platform then game.print(platform.name .. ' ' .. serpent.line(getPlatformDimensions(platform))) end
	end
end

---@class FlightGui
---@field window LuaGuiElement
---@field close LuaGuiElement
---@field origin LuaGuiElement
---@field destination LuaGuiElement
---@field route_length LuaGuiElement
---@field platform LuaGuiElement
---@field width LuaGuiElement
---@field height LuaGuiElement
---@field weight LuaGuiElement
---@field thrusters table<string,{button:LuaGuiElement,count:LuaGuiElement}>
---@field throttle {slider:LuaGuiElement,input:LuaGuiElement}
---@field submit LuaGuiElement
---@field output LuaGuiElement

---@param gui LuaGuiElement
local function populateOriginSelector(gui)
	gui.selected_index = 1
	for i=#gui.items,2,-1 do
		gui.remove_item(i)
	end
	local keys = {""}
	for name,location in pairs(prototypes.space_location) do
		if not location.hidden then
			table.insert(keys, name)
			gui.add_item{"","[img=space-location."..name.."] ",location.localised_name}
		end
	end
	gui.tags = {keys=keys}
end

---@param gui LuaGuiElement
---@param origin LuaSpaceLocationPrototype
local function populateDestinationSelector(gui, origin)
	gui.selected_index = 1
	for i=#gui.items,2,-1 do
		gui.remove_item(i)
	end
	local targets = getConnectionsForLocation(origin)
	local keys = {""}
	for name,location in pairs(targets) do
		if not location.hidden then
			table.insert(keys, name)
			gui.add_item{"","[img=space-location."..name.."] ",location.localised_name}
		end
	end
	gui.tags = {keys=keys}
end

---@param gui LuaGuiElement
---@param force LuaForce
local function populatePlatformSelector(gui, force)
	gui.selected_index = 1
	for i=#gui.items,2,-1 do
		gui.remove_item(i)
	end
	local keys = {""}
	for pid,plt in pairs(force.platforms) do
		table.insert(keys, pid)
		gui.add_item(plt.name)
	end
	gui.tags = {keys=keys}
end

---@param player LuaPlayer
---@return FlightGui
local function createGui(player)
	local idx = player.index
	if storage.gui[idx] then return storage.gui[idx] end
	local screen = player.gui.screen
	local window = screen.add{type="frame", direction="vertical"}
	local title_flow = window.add{type="flow", style="frame_header_flow"}
	local title = title_flow.add{type="label", caption="Flight Time Calculator", style="frame_title"}
	title.style.top_margin = -4
	title.style.bottom_padding = 4
	title.drag_target = window
	local pusher = title_flow.add{type="empty-widget", style="draggable_space_header"}
	pusher.style.horizontally_stretchable = true
	pusher.style.right_margin = 4
	pusher.style.height = 24
	pusher.drag_target = window
	local close = title_flow.add{type="sprite-button", style="close_button", sprite="utility/close"}

	local frame = window.add{type="frame", style="inside_shallow_frame_with_padding", direction="vertical"}
	local content = frame.add{type="flow", direction="vertical"}
	-- content.style.vertical_spacing = 8

	local flight_path = content.add{type="flow", direction="vertical"}
	local origin_selection = flight_path.add{type="drop-down", items={"Origin..."}, selected_index=1}
	populateOriginSelector(origin_selection)

	local destination_selection = flight_path.add{type="drop-down", items={"Destination..."}, selected_index=1, enabled=false}
	destination_selection.style.horizontally_stretchable = true

	local route = flight_path.add{type="flow", direction="horizontal"}
	local route_length = route.add{type="label", caption="Distance: --km"}

	content.add{type="line"}

	local platform = content.add{type="flow", direction="vertical"}
	local platform_selection = platform.add{type="drop-down", items={"Platform..."}, selected_index=1}
	platform_selection.style.horizontally_stretchable = true
	populatePlatformSelector(platform_selection, player.force)

	local platform_size = platform.add{type="flow", direction="horizontal"}
	platform_size.style.vertical_align = "center"
	platform_size.add{type="label", caption="Size:"}
	platform_size.add{type="label", caption="W:"}
	local platform_width = platform_size.add{type="textfield", numeric=true, style="short_number_textfield"}
	platform_size.add{type="label", caption="x"}
	platform_size.add{type="label", caption="H:"}
	local platform_height = platform_size.add{type="textfield", numeric=true, style="short_number_textfield"}
	local platform_mass = platform.add{type="flow", direction="horizontal"}
	platform_mass.style.vertical_align = "center"
	platform_mass.add{type="label", caption="Weight:"}
	local platform_weight = platform_mass.add{type="textfield", numeric=true, style="short_number_textfield"}
	platform_mass.add{type="label", caption="kg"}

	local thrusters = {}
	for name,thruster in pairs(prototypes.get_entity_filtered{{filter="type",type="thruster"}}) do
		if not thruster.hidden then
			local row = platform.add{type="flow", direction="horizontal"}
			row.style.vertical_align = "center"
			local btn = row.add{type="choose-elem-button", elem_type="entity-with-quality", elem_filters={{filter="name", name=name}}, ["entity-with-quality"]={name=name}}
			local count = row.add{type="textfield", numeric=true, style="short_number_textfield"}
			row.add{type="label", caption=thruster.localised_name}
			thrusters[name] = {button=btn, count=count}
		end
	end

	local throttle = platform.add{type="flow", direction="horizontal"}
	throttle.style.vertical_align = "center"
	throttle.add{type="label", caption="Throttle:"}
	local throttle_slider = throttle.add{type="slider", minimum_value=0, maximum_value=1, value=1, value_step=0.01}
	throttle_slider.style.horizontally_stretchable = true
	local throttle_input = throttle.add{type="textfield", numeric=true, style="slider_value_textfield", text="100", lose_focus_on_confirm=true}
	throttle.add{type="label", caption="%"}

	content.add{type="line"}

	local results = content.add{type="flow", direction="vertical"}
	local calculate = results.add{type="button", style="green_button", caption="Calculate", enabled=false}
	local output = results.add{type="label", caption="Results print here"}
	output.style.single_line = false

	content.add{type="line"}

	content.add{type="label", caption="I'm accepting PRs for a better GUI!"}

	storage.gui[idx] = {
		window = window,
		close = close,
		origin = origin_selection,
		destination = destination_selection,
		route_length = route_length,
		platform = platform_selection,
		width = platform_width,
		height = platform_height,
		weight = platform_weight,
		thrusters = thrusters,
		throttle = {
			slider = throttle_slider,
			input = throttle_input
		},
		submit = calculate,
		output = output
	}
	return storage.gui[idx]
end

script.on_init(function()
	-- local perf = helpers.create_profiler()
	storage.platform_tiles = {}
	for _,surface in pairs(game.surfaces) do
		local platform = surface.platform
		if platform then
			local idx = platform.index
			storage.platform_tiles[idx] = measureSpacePlatform(platform)
		end
	end
	-- debugPrintPlatforms()
	-- game.print(perf)

	storage.gui = {}
end)

script.on_event(defines.events.on_space_platform_built_tile, function(event)
	-- local perf = helpers.create_profiler()
	local platform = event.platform
	local idx = platform.index
	local tiles = storage.platform_tiles[idx]
	if tiles then
		addTilesToBox(tiles, event.tiles)
	else
		storage.platform_tiles[idx] = measureSpacePlatform(platform)
	end
	-- debugPrintPlatforms()
	-- game.print(perf)
end)

script.on_event(defines.events.on_space_platform_mined_tile, function(event)
	-- local perf = helpers.create_profiler()
	local platform = event.platform
	local idx = platform.index
	local tiles = storage.platform_tiles[idx]
	if tiles then
		removeTilesFromBox(tiles, event.tiles)
	end
	-- debugPrintPlatforms()
	-- game.print(perf)
end)

commands.add_command("ftc", "Show Flight Time Calculator", function(cmd)
	local player = game.players[cmd.player_index]
	local gui = createGui(player)
	player.opened = gui.window
	populatePlatformSelector(gui.platform, player.force)
	gui.window.visible = true
	gui.window.force_auto_center()
end)

script.on_event(defines.events.on_gui_click, function(event)
	local idx = event.player_index
	local player = game.players[idx]
	---@type FlightGui
	local gui = storage.gui[idx]
	if not gui then return end
	if event.element == gui.close then
		if player.opened == gui.window then
			player.opened = nil
		end
	elseif event.element == gui.submit then
		local origin = prototypes.space_location[gui.origin.tags.keys[gui.origin.selected_index]]
		local destination = prototypes.space_location[gui.destination.tags.keys[gui.destination.selected_index]]
		local width = tonumber(gui.width.text) or 10
		local height = tonumber(gui.height.text) or 10
		local weight = tonumber(gui.weight.text) or 40000
		local thrusters = {}
		for name,row in pairs(gui.thrusters) do
			local quality = prototypes.quality[row.button.elem_value.quality]
			-- quality thrusters consume fluid based on the multiplier, which increases thrust by an equivalent amount
			-- so basically a Legendary Thruster (x2.5 multiplier) is equivalent to 2.5 normal thrusters.
			thrusters[name] = tonumber(row.count.text) * quality.default_multiplier
		end
		local fuel_ratio = gui.throttle.slider.slider_value
		local arrival, err = calculateTravelTime(origin, destination, width, height, weight, thrusters, fuel_ratio)
		if err then
			gui.output.caption = {"", "Error: ", err}
		else
			local result = {"", "Travel time: ", formatTime(arrival/60)}
			local _, consumption = evaluateThrustForFuel(thrusters, fuel_ratio)
			for fuel,amount in pairs(consumption) do
				if amount > 0 then
					table.insert(result, {"",
						"\n- Consumed ",
						math.floor(arrival * amount + 0.999),
						" [img=fluid."..fuel.."] ",
						prototypes.fluid[fuel].localised_name,
						" (",
						math.floor(60 * amount + 0.999),
						"/s)"
					})
				end
			end
			gui.output.caption = result
		end
	end
end)

script.on_event(defines.events.on_gui_closed, function(event)
	local idx = event.player_index
	---@type FlightGui
	local gui = storage.gui[idx]
	if not gui then return end
	if event.element == gui.window then
		gui.window.visible = false
	end
end)

script.on_event(defines.events.on_gui_selection_state_changed, function(event)
	local idx = event.player_index
	local player = game.players[idx]
	---@type FlightGui
	local gui = storage.gui[idx]
	if not gui then return end
	if event.element == gui.origin then
		gui.destination.selected_index = 1
		for i=#gui.destination.items,2,-1 do
			gui.destination.remove_item(i)
		end
		gui.submit.enabled = false
		if gui.origin.selected_index == 1 then
			gui.destination.enabled = false
		else
			local origin = prototypes.space_location[gui.origin.tags.keys[gui.origin.selected_index]]
			populateDestinationSelector(gui.destination, origin)
			gui.destination.enabled = true
		end
	elseif event.element == gui.destination then
		local route = gui.destination.selected_index > 1 and findSpaceRoute(
			prototypes.space_location[gui.origin.tags.keys[gui.origin.selected_index]],
			prototypes.space_location[gui.destination.tags.keys[gui.destination.selected_index]]
		) or nil
		if route == nil then
			gui.route_length.caption = "Distance: --km"
			gui.submit.enabled = false
		else
			gui.route_length.caption = {"", "Distance: ", route.length, "km"}
			if (tonumber(gui.width.text) or 0) > 0 and (tonumber(gui.height.text) or 0) > 0 and (tonumber(gui.weight.text) or 0) > 0 then
				gui.submit.enabled = true
			else
				gui.submit.enabled = false
			end
		end
	elseif event.element == gui.platform then
		if gui.platform.selected_index > 1 then
			local platform = player.force.platforms[gui.platform.tags.keys[gui.platform.selected_index]]
			if not platform then
				populatePlatformSelector(gui.platform, player.force)
				return
			end
			local size = getPlatformDimensions(platform)
			gui.width.text = tostring(size.width)
			gui.height.text = tostring(size.height)
			gui.weight.text = tostring(platform.weight)
			local thrusters = getPlatformThrusters(platform)
			for name,row in pairs(gui.thrusters) do
				row.count.text = tostring(thrusters[name] or 0)
			end
			if gui.destination.selected_index > 1 then
				gui.submit.enabled = true
			else
				gui.submit.enabled = false
			end
		end
	end
end)

script.on_event(defines.events.on_gui_text_changed, function(event)
	local idx = event.player_index
	local player = game.players[idx]
	---@type FlightGui
	local gui = storage.gui[idx]
	if not gui then return end
	if event.element == gui.throttle.input then
		gui.throttle.slider.slider_value = (tonumber(gui.throttle.input.text) or 0) / 100
	end
end)

script.on_event(defines.events.on_gui_value_changed, function(event)
	local idx = event.player_index
	local player = game.players[idx]
	---@type FlightGui
	local gui = storage.gui[idx]
	if not gui then return end
	if event.element == gui.throttle.slider then
		gui.throttle.input.text = tostring(math.floor(gui.throttle.slider.slider_value * 100 + 0.5))
	end
end)

script.on_configuration_changed(function(data)
	local version = storage.version or 0
	if version < 1 then
		storage.version = 1
		for _,gui in pairs(storage.gui) do
			---@cast gui FlightGui
			gui.throttle.slider.set_slider_value_step(0.01)
			gui.throttle.slider.set_slider_discrete_values(true)
		end
	end
end)
