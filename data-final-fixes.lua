local gravity_values = {
	type = 'mod-data',
	name = 'ftc-gravity',
	data = {}
}
for name,planet in pairs(data.raw['space-location']) do
	gravity_values.data[name] = planet.gravity_pull or 0
end
for name,planet in pairs(data.raw['planet']) do
	gravity_values.data[name] = planet.gravity_pull or 0
end
data:extend{gravity_values}
--[[
Thrust (kN) = (fuel value + oxidizer value (J)) * fluid_usage * effectivity
While there technically can be "no filter set" on thruster fluid boxes, in practice this breaks things.

Thrust will need to be calculated based on thrusters. Weight is a property of the platform object.
Height and weight... those will need to be tracked and/or calculated...

```lua
helpers.evaluate_expression(prototypes.utility_constants.space_platform_acceleration_expression, {speed, thrust, weight, width, height})
```
]]--
