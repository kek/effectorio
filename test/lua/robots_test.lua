-- Pure Lua 5.4 mocks for robot requests, network observation, ghosts and
-- deconstruction orders; no Factorio server.
package.path = 'mods/effectorio/?.lua;' .. package.path
defines = {direction = {north = 0, east = 4, south = 8, west = 12},
  build_check_type = {manual_ghost = 'manual_ghost'}}
prototypes = {item = {['iron-plate'] = {}, ['repair-pack'] = {}},
  entity = {['requester-chest'] = {items_to_place_this = {{name = 'requester-chest'}}},
    ['iron-chest'] = {items_to_place_this = {{name = 'iron-chest'}}},
    ['tree-01'] = {}}}
local function check(ok, code, message) if not ok then error({code = code, message = message}, 0) end end
local function integer(v, label, lo, hi)
  check(type(v) == 'number' and v >= lo and v <= hi and v == math.floor(v), 'invalid_argument', label)
  return v
end
local function position(p) return {x = p.x, y = p.y} end
local function distance(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
local function fails(code, fn)
  local ok, err = pcall(fn)
  assert(not ok and type(err) == 'table' and err.code == code, 'expected ' .. code .. ', got ' .. tostring(err and err.code or err))
end

local function section()
  local s = {slots = {}, is_manual = true, filters_count = 0}
  s.set_slot = function(i, f) s.slots[i] = f; s.filters_count = math.max(s.filters_count, i) end
  s.clear_slot = function(i) s.slots[i] = nil end
  s.get_slot = function(i) return s.slots[i] or {} end
  return s
end
local function point()
  local p = {sections = {}}
  p.sections_count = 0
  p.add_section = function() local s = section(); p.sections[#p.sections + 1] = s; p.sections_count = #p.sections; return s end
  p.get_section = function(i) return p.sections[i] end
  return p
end

local force = {name = 'player', character_logistic_requests = true}
local network = {cells = {1, 2}, all_construction_robots = 10, available_construction_robots = 7,
  all_logistic_robots = 3, available_logistic_robots = 3,
  get_contents = function() return {{name = 'iron-plate', quality = 'normal', count = 5},
    {name = 'repair-pack', quality = 'normal', count = 40}} end}
local entities, created, marks = {}, {}, {}
local surface = {
  is_chunk_generated = function() return true end,
  find_entities_filtered = function(f)
    assert(f.limit == 2)
    local out = {}
    for _, e in ipairs(entities) do
      if e.name == f.name and e.position.x == f.position.x and e.position.y == f.position.y then out[#out + 1] = e end
    end
    return out
  end,
  find_logistic_network_by_position = function(p, fo) assert(fo == force); return p.x < 50 and network or nil end,
  can_place_entity = function(spec) assert(spec.build_check_type == 'manual_ghost'); return spec.position.x ~= 9 end,
  create_entity = function(spec)
    assert(spec.name == 'entity-ghost')
    created[#created + 1] = spec
    return {valid = true, ghost_name = spec.inner_name, position = {x = spec.position.x + 0.5, y = spec.position.y + 0.5}}
  end}
local bot_point = point()
local c = {valid = true, position = {x = 0, y = 0}, force = force, surface = surface,
  get_requester_point = function() return bot_point end}
local requester_point = point()
local function add(name, type, x, y, extra)
  local e = {name = name, type = type, force = force, position = {x = x, y = y}}
  e.order_deconstruction = function(fo) assert(fo == force); marks[e] = true; return true end
  e.cancel_deconstruction = function() marks[e] = nil end
  e.to_be_deconstructed = function() return marks[e] == true end
  for k, v in pairs(extra or {}) do e[k] = v end
  entities[#entities + 1] = e
  return e
end
add('requester-chest', 'logistic-container', 2, 0, {get_requester_point = function() return requester_point end})
add('iron-chest', 'container', 3, 0, {get_requester_point = function() return nil end})
local tree = add('tree-01', 'tree', 4, 0, {force = {name = 'neutral'}})
add('iron-chest', 'container', 5, 0); add('iron-chest', 'container', 5, 0)

local dead = false
local methods = {}
require('robots').register(methods, {check = check, integer = integer, position = position, distance = distance,
  character = function() check(not dead, 'no_character', 'dead'); return c end,
  observer = function() return dead and {position = c.position, force = force, surface = surface} or c end})

-- Bot requests replace the first section and read back what was applied.
local r = methods.set_bot_requests{requests = {{item = 'iron-plate', count = 50}, {item = 'repair-pack', count = 10}}}
assert(#r.requests == 2 and r.requests[1].item == 'iron-plate' and r.requests[1].count == 50)
assert(bot_point.sections[1].slots[1].value.quality == 'normal')
r = methods.set_bot_requests{requests = {{item = 'repair-pack', count = 5}}}
assert(#r.requests == 1 and r.requests[1].item == 'repair-pack' and bot_point.sections_count == 1)
fails('invalid_argument', function() methods.set_bot_requests{requests = {{item = 'nope', count = 1}}} end)
fails('invalid_argument', function() methods.set_bot_requests{requests = {{item = 'iron-plate', count = 1}, {item = 'iron-plate', count = 2}}} end)
force.character_logistic_requests = false
fails('not_researched', function() methods.set_bot_requests{requests = {}} end)
force.character_logistic_requests = true

-- Chest requests only for requester and buffer chests.
r = methods.set_chest_requests{name = 'requester-chest', position = {x = 2, y = 0}, requests = {{item = 'iron-plate', count = 100}}}
assert(r.requests[1].count == 100)
fails('invalid_target', function() methods.set_chest_requests{name = 'iron-chest', position = {x = 3, y = 0}, requests = {}} end)
fails('not_found', function() methods.set_chest_requests{name = 'requester-chest', position = {x = 9, y = 0}, requests = {}} end)
fails('ambiguous_target', function() methods.order_deconstruction{name = 'iron-chest', position = {x = 5, y = 0}} end)

-- Network observation, inside and outside coverage.
local l = methods.inspect_logistics{position = {x = 1, y = 1}}
assert(l.covered and l.roboports == 2 and l.construction_robots == 10 and l.construction_available == 7)
assert(l.items[1].name == 'repair-pack' and #l.items == 2 and not l.truncated)
assert(#l.requests == 1 and l.requests[1].item == 'repair-pack')
assert(not methods.inspect_logistics{position = {x = 60, y = 0}}.covered)
fails('out_of_range', function() methods.inspect_logistics{position = {x = 65, y = 0}} end)

-- Ghosts and deconstruction orders.
local g = methods.place_ghost{name = 'iron-chest', position = {x = 6, y = 6}, direction = 'east'}
assert(g.name == 'iron-chest' and g.position.x == 6.5 and created[1].direction == 4 and created[1].force == force)
fails('blocked', function() methods.place_ghost{name = 'iron-chest', position = {x = 9, y = 0}, direction = 'north'} end)
fails('invalid_argument', function() methods.place_ghost{name = 'tree-01', position = {x = 6, y = 6}, direction = 'north'} end)
fails('invalid_argument', function() methods.place_ghost{name = 'iron-chest', position = {x = 6, y = 6}, direction = 'up'} end)
local d = methods.order_deconstruction{name = 'tree-01', position = {x = 4, y = 0}}
assert(d.marked and marks[tree])
d = methods.order_deconstruction{name = 'tree-01', position = {x = 4, y = 0}, cancel = true}
assert(not d.marked)

-- Without a character: observation still works, mutations do not.
dead = true
assert(methods.inspect_logistics{position = {x = 1, y = 1}}.covered)
assert(#methods.inspect_logistics{position = {x = 1, y = 1}}.requests == 0)
fails('no_character', function() methods.place_ghost{name = 'iron-chest', position = {x = 6, y = 6}, direction = 'east'} end)
print('robots tests passed')
