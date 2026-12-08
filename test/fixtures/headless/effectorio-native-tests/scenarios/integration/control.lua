-- Isolated engine tests, never installed by scripts/server. No fixture runs in
-- ordinary saves: this requires Factorio's offline --test-scenario test argument.
assert(script.test_arg == 'effectorio-native-tests/v1', 'Use the isolated headless test runner')
assert(script.active_mods.base == '2.1.25', 'These tests require Factorio 2.1.25')

local actor, chest, source, carried, assembler2, assembler3
local completed, current = {}, 'setup'
local function eq(actual, expected)
  assert(actual == expected, 'expected ' .. tostring(expected) .. ', got ' .. tostring(actual))
end
local function request(method, args)
  local envelope = {method = method, args = args, bot = 'default'}
  local response = remote.call('bot', 'request', envelope)
  helpers.write_file('native-effects.jsonl', helpers.table_to_json{
    case_name = current, request = envelope, response = response} .. '\n', true)
  return response
end
local function ok(method, args)
  local response = request(method, args)
  assert(response.ok, helpers.table_to_json(response))
  return response.data
end
local function reject(code, method, args)
  local response = request(method, args)
  assert(not response.ok, 'unexpected acceptance')
  eq(response.error.code, code)
end
local function transfer(direction, item, quality, count, legacy, target, inventory_name)
  target = target or chest
  local args = {entity = target.name, position = target.position, inventory = inventory_name or 'main',
    direction = direction, item = item, count = count}
  if not legacy then args.quality = quality end
  return legacy and 'transfer' or 'transfer_quality', args
end
local function move(...)
  local method, args = transfer(...)
  return ok(method, args)
end
local function count(inv, item, quality)
  return inv.get_item_count{name = item, quality = quality}
end
local function stack(inv, item, quality)
  local found = inv.find_item_stack{name = item, quality = quality}
  assert(found, 'missing native stack')
  return found
end
local function empty_items()
  carried.clear(); source.clear(); source.set_bar()
end
local function recipe_args(e, recipe)
  return {name = e.name, position = e.position, recipe = recipe}
end
local function selected(e, name)
  local recipe, quality = e.get_recipe()
  eq(recipe and recipe.name, name); eq(quality.name, 'normal')
end
local function set(e, name)
  eq(ok('set_recipe', recipe_args(e, name)).recipe, name)
  selected(e, name)
end
local function prepare(e, name)
  e.recipe_locked = false; e.crafting_progress = 0; e.bonus_progress = 0
  for _, kind in ipairs{'crafter_input', 'crafter_output', 'crafter_trash', 'assembling_machine_dump'} do
    local inv = e.get_inventory(defines.inventory[kind])
    if inv then inv.clear() end
  end
  local modules = e.get_module_inventory(); if modules then modules.clear() end
  for i = 1, e.fluids_count do e.remove_fluid(i, 1000000000) end
  assert(not next(e.set_recipe(name, 'normal')), 'fixture setup unexpectedly ejected items')
  selected(e, name)
end
local function transport_snapshot(e)
  local lanes = {}
  for i = 1, e.get_max_transport_line_index() do
    lanes[i] = {index = i, items = e.get_transport_line(i).get_contents()}
  end
  return lanes
end
local function transport_signature(lanes)
  local rows = {}
  for _, lane in ipairs(lanes) do
    rows[#rows + 1] = lane.index .. ':present'
    for _, item in ipairs(lane.items) do
      rows[#rows + 1] = lane.index .. ':' .. item.name .. '@' .. item.quality .. '=' .. item.count
    end
  end
  table.sort(rows)
  return table.concat(rows, '\n')
end
local function test(name, body)
  current = name
  body()
  completed[#completed + 1] = name
  log('EFFECTORIO_NATIVE_PASS ' .. name)
end

local function setup()
  local surface = game.surfaces.nauvis
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  for _, e in pairs(surface.find_entities_filtered{area = {{-16, -16}, {16, 16}}}) do
    if e.type ~= 'character' then e.destroy() end
  end
  local tiles = {}
  for x = -16, 16 do for y = -16, 16 do
    tiles[#tiles + 1] = {name = 'stone-path', position = {x, y}}
  end end
  surface.set_tiles(tiles)
  local force = game.forces.player
  for _, name in ipairs{'iron-gear-wheel', 'copper-cable', 'electric-engine-unit', 'sulfur'} do
    assert(force.recipes[name], 'missing fixture recipe ' .. name).enabled = true
  end
  local spawned = ok('spawn', {position = {x = 0, y = 0}})
  local actors = surface.find_entities_filtered{type = 'character', position = spawned.position, radius = 0.1}
  eq(#actors, 1); actor = actors[1]; carried = actor.get_main_inventory()
  chest = assert(surface.create_entity{name = 'iron-chest', position = {3.5, 0.5}, force = force})
  source = chest.get_inventory(defines.inventory.chest)
  assembler2 = assert(surface.create_entity{name = 'assembling-machine-2', position = {-2.5, 3.5}, force = force})
  assembler3 = assert(surface.create_entity{name = 'assembling-machine-3', position = {3.5, 4.5}, force = force})
end

local function run()
  setup()
  test('transport-tiers-qualities-and-modded-prototypes', function()
    for _, family in ipairs{
      {'transport-belt',2,{'transport-belt','fast-transport-belt','express-transport-belt','native-test-belt'}},
      {'underground-belt',4,{'underground-belt','fast-underground-belt','express-underground-belt','native-test-underground'}},
      {'splitter',8,{'splitter','fast-splitter','express-splitter','native-test-splitter'}}
    } do
      for _, name in ipairs(family[3]) do for _, quality in ipairs{'normal','uncommon','rare','epic','legendary'} do
        local direction = quality == 'normal' and defines.direction.north or defines.direction.east
        local p = {4.5,-4.5}
        if family[1]=='splitter' then
          p = direction == defines.direction.north and {4,-4.5} or {4.5,-4}
        end
        local force = quality == 'rare' and game.forces.enemy or actor.force
        local e = assert(actor.surface.create_entity{name=name,position=p,direction=direction,quality=quality,force=force})
        eq(e.type,family[1]); eq(e.quality.name,quality)
        eq(e.get_max_transport_line_index(),family[2])
        assert(e.get_transport_line(1).insert_at_back{name='iron-plate',quality='rare',count=1})
        assert(e.get_transport_line(2).insert_at_back{name='copper-plate',quality='uncommon',count=1})
        local before = transport_signature(transport_snapshot(e))
        local snapshot = ok('inspect_transport',{name=e.name,position=e.position})
        eq(snapshot.name,name); eq(snapshot.direction,direction)
        eq(snapshot.position.x,e.position.x); eq(snapshot.position.y,e.position.y)
        eq(#snapshot.lanes,family[2])
        for i,lane in ipairs(snapshot.lanes) do eq(lane.index,i) end
        eq(transport_signature(snapshot.lanes),before)
        eq(transport_signature(transport_snapshot(e)),before)
        eq(e.direction,direction); eq(e.force,force); eq(e.quality.name,quality)
        assert(carried.is_empty())
        e.destroy()
      end end
    end
  end)
  test('transport-invalid-targets-and-bounds', function()
    local args = {name=chest.name,position=chest.position}
    reject('unsupported_transport','inspect_transport',args)
    local ghost = assert(actor.surface.create_entity{name='entity-ghost',inner_name='transport-belt',position={4.5,-4.5},force=actor.force})
    eq(ghost.ghost_name,'transport-belt')
    reject('unsupported_transport','inspect_transport',{name='entity-ghost',position=ghost.position})
    assert(ghost.valid); ghost.destroy()
    reject('invalid_argument','inspect_transport',{name='unknown-native-transport-prototype',position={x=4.5,y=-4.5}})
    reject('not_found','inspect_transport',{name='fast-splitter',position={x=4,y=-4.5}})
    reject('out_of_range','inspect_transport',{name='express-transport-belt',position={x=65,y=0}})
    assert(carried.is_empty()); assert(source.is_empty())
  end)
  test('quality-agnostic-entity-and-machine-inspection', function()
    for _, name in ipairs{'iron-chest','storage-chest','assembling-machine-2'} do
      for _, quality in ipairs{'normal','uncommon','rare','epic','legendary'} do
        local e=assert(actor.surface.create_entity{name=name,position={4.5,-4.5},quality=quality,force=actor.force})
        local inv
        if e.type=='assembling-machine' then
          assert(not next(e.set_recipe('iron-gear-wheel','normal')))
          inv=e.get_inventory(defines.inventory.crafter_input)
          eq(inv.insert{name='iron-plate',count=1},1)
          assert(e.get_output_inventory()[1].set_stack{name='iron-gear-wheel',count=1})
          eq(e.get_module_inventory().insert{name='speed-module',quality='rare',count=1},1)
        else
          inv=e.get_inventory(defines.inventory.chest)
          eq(inv.insert{name='iron-plate',quality='rare',count=5},5)
        end
        e.health=e.health-1
        local health, max_health=e.health,e.prototype.get_max_health(e.quality)
        for _, method in ipairs{'inspect_entity','inspect_machine'} do
          local s=ok(method,{name=e.name,position=e.position})
          eq(s.name,e.name);eq(s.position.x,e.position.x);eq(s.position.y,e.position.y)
          if e.type=='assembling-machine' then
            eq(s.input[1].count,1);eq(s.output[1].count,1)
            eq(s.modules[1].quality,'rare');eq(s.modules[1].count,1)
            if method=='inspect_machine' then eq(s.recipe,'iron-gear-wheel') end
          else
            eq(s.inventory[1].count,5);eq(s.inventory[1].quality,'rare')
          end
          if method=='inspect_machine' then eq(s.health,health);eq(s.max_health,max_health) end
        end
        if quality~='normal' then
          if e.type=='assembling-machine' then
            reject('not_found','set_recipe',recipe_args(e,'copper-cable'))
          else
            local method,args=transfer('take','iron-plate','rare',1,false,e)
            reject('invalid_target',method,args)
          end
        end
        eq(e.health,health);eq(e.quality.name,quality);eq(e.force,actor.force)
        eq(inv.get_item_count{name='iron-plate',quality=e.type=='assembling-machine' and 'normal' or 'rare'},e.type=='assembling-machine' and 1 or 5)
        assert(carried.is_empty());e.destroy()
      end
    end
  end)
  test('inspection-privacy-ambiguity-and-range', function()
    local enemy=assert(actor.surface.create_entity{name='assembling-machine-2',position={4.5,-4.5},quality='legendary',force=game.forces.enemy})
    assert(not next(enemy.set_recipe('iron-gear-wheel','normal')))
    eq(enemy.get_inventory(defines.inventory.crafter_input).insert{name='iron-plate',count=1},1)
    eq(enemy.get_module_inventory().insert{name='speed-module',quality='rare',count=1},1)
    local s=ok('inspect_entity',{name=enemy.name,position=enemy.position})
    eq(s.inventory,nil);eq(s.input,nil);eq(s.output,nil);eq(s.modules,nil)
    s=ok('inspect_machine',{name=enemy.name,position=enemy.position})
    eq(#s.inventory,0);eq(#s.input,0);eq(#s.output,0);eq(#s.modules,0);eq(s.recipe,'')
    eq(enemy.get_module_inventory().get_item_count{name='speed-module',quality='rare'},1)
    enemy.destroy()
    local first=assert(actor.surface.create_entity{name='iron-chest',position={4.5,-4.5},force=actor.force})
    local second=assert(actor.surface.create_entity{name='iron-chest',position={4.5,-4.5},quality='rare',force=actor.force})
    assert(first.valid and second.valid)
    eq(#actor.surface.find_entities_filtered{name='iron-chest',position=first.position,limit=2},2)
    reject('ambiguous_target','inspect_entity',{name='iron-chest',position=first.position})
    reject('ambiguous_target','inspect_machine',{name='iron-chest',position=first.position})
    first.destroy();second.destroy()
    actor.surface.request_to_generate_chunks({80,0},0);actor.surface.force_generate_chunk_requests()
    local far=assert(actor.surface.create_entity{name='iron-chest',position={80.5,0.5},quality='legendary',force=actor.force})
    eq(far.get_inventory(defines.inventory.chest).insert{name='iron-plate',quality='rare',count=3},3)
    s=ok('inspect_entity',{name=far.name,position=far.position})
    eq(s.inventory[1].count,3);eq(s.position.x,80.5)
    reject('out_of_range','inspect_machine',{name=far.name,position=far.position})
    far.destroy()
    for _, method in ipairs{'inspect_entity','inspect_machine'} do
      reject('invalid_argument',method,{name='unknown-native-inspection-prototype',position={x=4.5,y=-4.5}})
      reject('not_found',method,{name='iron-chest',position={x=4.5,y=-4.5}})
    end
    assert(carried.is_empty())
  end)
  test('corpse-inspection-privacy-and-proximity', function()
    local p={x=6.25,y=-1.25}
    local npc=assert(actor.surface.create_entity{name='character',position=p,force=actor.force})
    eq(npc.get_main_inventory().insert{name='iron-plate',quality='rare',count=3},3)
    assert(npc.die())
    local corpses=actor.surface.find_entities_filtered{name='character-corpse',position=p,radius=0.1,limit=2}
    eq(#corpses,1);local corpse=corpses[1]
    assert(not game.get_player(corpse.character_corpse_player_index))
    corpse.force=actor.force -- Also exercise the friendly-force privacy branch.
    local point={x=6.5,y=-1}
    local s=ok('inspect_entity',{name=corpse.name,position=point})
    eq(s.inventory[1].count,3);eq(s.inventory[1].quality,'rare')
    eq(s.position.x,corpse.position.x);eq(s.position.y,corpse.position.y)
    assert(game.get_player(1),'offline runner must supply a test player')
    corpse.character_corpse_player_index=1
    s=ok('inspect_entity',{name=corpse.name,position=point})
    eq(s.inventory,nil);eq(s.output and #s.output or 0,0)
    eq(corpse.get_inventory(defines.inventory.character_corpse).get_item_count{name='iron-plate',quality='rare'},3)
    corpse.destroy();assert(carried.is_empty())
  end)
  test('exact-quality-and-legacy', function()
    empty_items()
    for _, quality in ipairs{'normal', 'uncommon', 'rare', 'epic', 'legendary'} do
      eq(source.insert{name = 'iron-plate', quality = quality, count = 5}, 5)
    end
    for _, quality in ipairs{'normal', 'uncommon', 'rare', 'epic', 'legendary'} do
      local receipt = move('take', 'iron-plate', quality, 3)
      eq(receipt.count, 3); eq(receipt.quality, quality)
      eq(count(carried, 'iron-plate', quality), 3)
      eq(count(source, 'iron-plate', quality), 2)
      eq(move('give', 'iron-plate', quality, 3).count, 3)
      eq(count(source, 'iron-plate', quality), 5)
    end
    local legacy = move('take', 'iron-plate', 'normal', 2, true)
    eq(legacy.count, 2); eq(legacy.quality, nil)
    eq(move('give', 'iron-plate', 'normal', 2, true).count, 2)
    eq(count(source, 'iron-plate', 'rare'), 5)
  end)
  test('no-quality-substitution', function()
    empty_items()
    eq(source.insert{name = 'iron-plate', count = 10}, 10)
    local method, args = transfer('take', 'iron-plate', 'rare', 1)
    reject('no_item', method, args)
    eq(count(source, 'iron-plate', 'normal'), 10); assert(carried.is_empty())
    args.quality = 'unknown-native-test-quality'
    reject('invalid_quality', method, args)
    eq(count(source, 'iron-plate', 'normal'), 10); assert(carried.is_empty())
  end)
  test('rare-partial-capacity', function()
    empty_items(); source.set_bar(2)
    eq(carried.insert{name = 'iron-plate', quality = 'rare', count = 150}, 150)
    local r = move('give', 'iron-plate', 'rare', 150)
    eq(r.count, 100); eq(r.quality, 'rare')
    eq(count(carried, 'iron-plate', 'rare'), 50)
    eq(count(source, 'iron-plate', 'rare'), 100)
    eq(move('take', 'iron-plate', 'rare', 100).count, 100)
    eq(count(carried, 'iron-plate', 'rare'), 150)
  end)
  test('partial-ammunition', function()
    empty_items()
    assert(source[1].set_stack{name = 'firearm-magazine', quality = 'rare', count = 1})
    source[1].ammo = 3
    move('take', 'firearm-magazine', 'rare', 1)
    eq(stack(carried, 'firearm-magazine', 'rare').ammo, 3)
    move('give', 'firearm-magazine', 'rare', 1)
    eq(stack(source, 'firearm-magazine', 'rare').ammo, 3)
  end)
  test('blueprint-metadata', function()
    empty_items()
    assert(source[1].set_stack{name = 'blueprint', count = 1})
    local bp = source[1]
    bp.set_blueprint_entities{{entity_number = 1, name = 'transport-belt',
      position = {0, 0}, direction = defines.direction.east}}
    bp.label = 'native-integration-blueprint'
    bp.set_blueprint_entity_tag(1, 'integration', 'preserved')
    local id = assert(bp.item_number)
    move('take', 'blueprint', 'normal', 1)
    bp = stack(carried, 'blueprint', 'normal')
    eq(bp.label, 'native-integration-blueprint'); eq(bp.item_number, id)
    eq(bp.get_blueprint_entities()[1].direction, defines.direction.east)
    eq(bp.get_blueprint_entity_tag(1, 'integration'), 'preserved')
    move('give', 'blueprint', 'normal', 1)
    eq(stack(source, 'blueprint', 'normal').item_number, id)
  end)
  test('equipped-armor', function()
    empty_items()
    assert(source[1].set_stack{name = 'power-armor-mk2', quality = 'rare', count = 1})
    local grid = assert(source[1].grid)
    local equipment = assert(grid.put{name = 'battery-equipment', quality = 'uncommon', position = {0, 0}})
    equipment.energy = 1234
    move('take', 'power-armor-mk2', 'rare', 1)
    equipment = assert(stack(carried, 'power-armor-mk2', 'rare').grid.get{0, 0})
    eq(equipment.name, 'battery-equipment'); eq(equipment.quality.name, 'uncommon'); eq(equipment.energy, 1234)
    move('give', 'power-armor-mk2', 'rare', 1)
    eq(stack(source, 'power-armor-mk2', 'rare').grid.get{0, 0}.energy, 1234)
  end)
  test('character-equipment-native-transfers', function()
    empty_items()
    local armor = actor.get_inventory(defines.inventory.character_armor)
    local guns = actor.get_inventory(defines.inventory.character_guns)
    local ammo = actor.get_inventory(defines.inventory.character_ammo)
    armor.clear(); guns.clear(); ammo.clear()
    carried[1].set_stack{name = 'power-armor-mk2', quality = 'rare', count = 1}
    carried[1].grid.put{name = 'battery-equipment', quality = 'uncommon', position = {0, 0}}
    carried[1].health = 0.7
    ok('equip', {inventory='armor',slot=1,main_slot=1,direction='equip'})
    eq(armor[1].quality.name, 'rare'); assert(math.abs(armor[1].health - 0.7) < 0.00001)
    eq(armor[1].grid.get{0,0}.quality.name, 'uncommon')
    carried[2].set_stack{name='pistol',count=1}
    ok('equip', {inventory='guns',slot=1,main_slot=2,direction='equip'})
    carried[3].set_stack{name='firearm-magazine',count=2}; carried[3].ammo=3
    ok('equip', {inventory='ammo',slot=1,main_slot=3,direction='equip'})
    eq(ammo[1].ammo, 3); eq(ammo[1].count, 2)
    local observed = ok('inspect_equipment', {})
    eq(#observed.slots, 7)
    carried[1].set_stack{name='iron-plate',count=1}
    reject('occupied_destination', 'equip', {inventory='guns',slot=1,main_slot=1,direction='unequip'})
    carried[1].clear()
    ok('equip', {inventory='ammo',slot=1,main_slot=3,direction='unequip'})
    eq(carried[3].ammo, 3); eq(carried[3].count, 2)
    ok('equip', {inventory='guns',slot=1,main_slot=2,direction='unequip'})
    carried[#carried].set_stack{name='iron-plate',count=1}
    reject('inventory_full', 'equip', {inventory='armor',slot=1,main_slot=1,direction='unequip'})
    carried[#carried].clear()
    ok('equip', {inventory='armor',slot=1,main_slot=1,direction='unequip'})
    eq(carried[1].quality.name, 'rare'); eq(carried[1].grid.get{0,0}.name, 'battery-equipment')
    reject('invalid_item', 'equip', {inventory='ammo',slot=2,main_slot=2,direction='equip'})
    reject('empty_source', 'equip', {inventory='guns',slot=2,main_slot=4,direction='equip'})
  end)
  test('damaged-stack', function()
    empty_items()
    assert(source[1].set_stack{name = 'iron-chest', quality = 'epic', count = 1})
    source[1].health = 0.4
    move('take', 'iron-chest', 'epic', 1)
    assert(math.abs(stack(carried, 'iron-chest', 'epic').health - 0.4) < 0.001)
    move('give', 'iron-chest', 'epic', 1)
    assert(math.abs(stack(source, 'iron-chest', 'epic').health - 0.4) < 0.001)
  end)
  test('logistic-container-inventories', function()
    for _, name in ipairs{'passive-provider-chest', 'active-provider-chest', 'storage-chest', 'buffer-chest', 'requester-chest'} do
      empty_items()
      local e = assert(actor.surface.create_entity{name=name,position={-3.5,-1.5},force=actor.force})
      eq(e.type, 'logistic-container')
      local inv=e.get_inventory(defines.inventory.chest)
      eq(inv.insert{name='iron-plate',quality='normal',count=10},10)
      eq(inv.insert{name='iron-plate',quality='rare',count=5},5)
      eq(move('take','iron-plate','rare',2,false,e).count,2)
      eq(move('give','iron-plate','rare',2,false,e).count,2)
      eq(move('take','iron-plate','normal',1,true,e).count,1)
      eq(move('give','iron-plate','normal',1,true,e).count,1)
      for _, method in ipairs{'inspect_entity','inspect_machine'} do
        local snapshot=ok(method,{name=e.name,position=e.position})
        local n=0
        for _, s in ipairs(snapshot.inventory) do n=n+s.count end
        eq(n,15); eq(#snapshot.modules,0)
      end
      inv.clear(); carried.clear()
      if inv.supports_bar() then
        eq(ok('set_chest_limit',{name=e.name,position=e.position,slots=1}).slots,1)
        eq(inv.get_bar(),2)
        eq(carried.insert{name='transport-belt',count=108},108)
        eq(move('give','transport-belt','normal',108,false,e).count,100)
        eq(move('take','transport-belt','normal',100,false,e).count,100)
        eq(count(carried,'transport-belt','normal'),108)
      else
        reject('unsupported_inventory','set_chest_limit',{name=e.name,position=e.position,slots=1})
      end
      e.destroy()
    end
  end)
  test('machine-module-transfers', function()
    empty_items(); prepare(assembler2,'iron-gear-wheel')
    local inv=assert(assembler2.get_module_inventory())
    eq(#inv,2)
    eq(carried.insert{name='speed-module',quality='rare',count=3},3)
    eq(carried.insert{name='speed-module',quality='normal',count=2},2)
    local r=move('give','speed-module','rare',3,false,assembler2,'modules')
    eq(r.count,2); eq(r.quality,'rare')
    eq(count(inv,'speed-module','rare'),2)
    eq(count(carried,'speed-module','rare'),1); eq(count(carried,'speed-module','normal'),2)
    eq(carried.insert{name='speed-module',quality='legendary',count=1},1)
    local full_method,full_args=transfer('give','speed-module','legendary',1,false,assembler2,'modules')
    reject('inventory_full',full_method,full_args)
    eq(count(inv,'speed-module','rare'),2); eq(count(carried,'speed-module','legendary'),1)
    for _, method in ipairs{'inspect_entity','inspect_machine'} do
      local snapshot=ok(method,{name=assembler2.name,position=assembler2.position})
      eq(snapshot.modules[1].name,'speed-module'); eq(snapshot.modules[1].quality,'rare'); eq(snapshot.modules[1].count,2)
    end
    reject('machine_not_empty','set_recipe',recipe_args(assembler2,'copper-cable'))
    eq(move('take','speed-module','rare',2,false,assembler2,'modules').count,2)
    eq(count(carried,'speed-module','rare'),3)
    set(assembler2,'copper-cable')
    eq(move('give','speed-module','normal',1,true,assembler2,'modules').count,1)
    eq(move('take','speed-module','normal',1,true,assembler2,'modules').count,1)
    eq(carried.insert{name='iron-plate',count=1},1)
    local method,args=transfer('give','iron-plate','normal',1,false,assembler2,'modules')
    reject('invalid_argument',method,args); eq(count(carried,'iron-plate','normal'),1)
    method,args=transfer('give','speed-module','rare',1,false,chest,'modules')
    reject('invalid_inventory',method,args); eq(count(carried,'speed-module','rare'),3)
    local beacon=assert(actor.surface.create_entity{name='beacon',position={-3.5,-4.5},force=actor.force})
    local beacon_modules=assert(beacon.get_module_inventory())
    eq(carried.insert{name='productivity-module',quality='rare',count=1},1)
    assert(not beacon_modules.can_insert(stack(carried,'productivity-module','rare')), 'fixture requires a native module incompatibility')
    method,args=transfer('give','productivity-module','rare',1,false,beacon,'modules')
    reject('inventory_full',method,args)
    assert(beacon_modules.is_empty()); eq(count(carried,'productivity-module','rare'),1)
    beacon.destroy()
  end)
  test('inventory-permission-guards', function()
    empty_items(); prepare(assembler2,'iron-gear-wheel')
    local inv=assembler2.get_module_inventory()
    eq(inv.insert{name='speed-module',quality='rare',count=1},1)
    assembler2.force=game.forces.enemy
    local method,args=transfer('take','speed-module','rare',1,false,assembler2,'modules')
    reject('invalid_target',method,args)
    local snapshot=ok('inspect_entity',{name=assembler2.name,position=assembler2.position})
    eq(snapshot.modules,nil)
    snapshot=ok('inspect_machine',{name=assembler2.name,position=assembler2.position})
    eq(#snapshot.modules,0); eq(count(inv,'speed-module','rare'),1)
    assembler2.force=actor.force; inv.clear()
    local e=assert(actor.surface.create_entity{name='storage-chest',position={14.5,0.5},force=actor.force})
    assert(not actor.can_reach_entity(e), 'fixture must be out of interaction reach')
    method,args=transfer('take','iron-plate','normal',1,false,e)
    reject('out_of_reach',method,args)
    e.destroy()
  end)
  test('dry-fluid-capable-assembler-tiers', function()
    for _, e in ipairs{assembler2, assembler3} do
      assert(next(e.prototype.fluidbox_prototypes), 'fixture must be genuinely fluid-capable')
      assert(e.prototype.ingredient_count >= 1)
      prepare(e, 'copper-cable')
      set(e, 'iron-gear-wheel'); set(e, 'copper-cable')
    end
  end)
  test('nonempty-input-output-and-modules', function()
    local e = assembler2
    prepare(e, 'iron-gear-wheel')
    local input = e.get_inventory(defines.inventory.crafter_input)
    eq(input.insert{name = 'iron-plate', count = 1}, 1)
    set(e, 'iron-gear-wheel') -- same-recipe no-op while nonempty
    reject('machine_not_empty', 'set_recipe', recipe_args(e, 'copper-cable'))
    selected(e, 'iron-gear-wheel'); eq(input.get_item_count('iron-plate'), 1)
    input.clear(); set(e, 'copper-cable')
    local output = e.get_output_inventory()
    assert(output[1].set_stack{name = 'copper-cable', count = 2})
    reject('machine_not_empty', 'set_recipe', recipe_args(e, 'iron-gear-wheel'))
    selected(e, 'copper-cable'); eq(output.get_item_count('copper-cable'), 2)
    output.clear()
    local modules = e.get_module_inventory()
    eq(modules.insert{name = 'speed-module', count = 1}, 1)
    reject('machine_not_empty', 'set_recipe', recipe_args(e, 'iron-gear-wheel'))
    eq(modules.get_item_count('speed-module'), 1)
    modules.clear(); set(e, 'iron-gear-wheel')
  end)
  test('native-progress-and-recipe-locks', function()
    local e = assembler2
    prepare(e, 'iron-gear-wheel')
    e.crafting_progress = 0.25
    reject('machine_not_empty', 'set_recipe', recipe_args(e, 'copper-cable'))
    eq(e.crafting_progress, 0.25); e.crafting_progress = 0
    e.bonus_progress = 0.25
    reject('machine_not_empty', 'set_recipe', recipe_args(e, 'copper-cable'))
    eq(e.bonus_progress, 0.25); e.bonus_progress = 0
    e.recipe_locked = true
    reject('recipe_locked', 'set_recipe', recipe_args(e, 'copper-cable'))
    set(e, 'iron-gear-wheel'); eq(e.recipe_locked, true)
    e.recipe_locked = false
  end)
  test('fluid-residue-is-preserved', function()
    local e = assembler2
    prepare(e, 'electric-engine-unit')
    eq(e.insert_fluid{name = 'lubricant', amount = 1}, 1)
    assert(e.fluids_count > 0)
    reject('machine_not_empty', 'set_recipe', recipe_args(e, 'iron-gear-wheel'))
    selected(e, 'electric-engine-unit')
    eq(e.get_fluid_contents().lubricant, 1)
    for i = 1, e.fluids_count do e.remove_fluid(i, 1000000000) end
    set(e, 'iron-gear-wheel')
    assert(not next(e.get_fluid_contents()))
  end)
  test('unsupported-and-locked-recipes', function()
    local e = assembler2
    prepare(e, 'iron-gear-wheel')
    -- Fluid recipes are allowed when the machine has matching fluid boxes.
    set(e, 'electric-engine-unit'); set(e, 'iron-gear-wheel')
    reject('unsupported_recipe', 'set_recipe', recipe_args(e, 'sulfur'))
    game.forces.player.recipes['copper-cable'].enabled = false
    reject('invalid_recipe', 'set_recipe', recipe_args(e, 'copper-cable'))
    selected(e, 'iron-gear-wheel')
  end)
  test('robot-logistics-and-construction', function()
    local surface, force = actor.surface, actor.force
    force.technologies['logistic-robotics'].researched = true
    local roboport = assert(surface.create_entity{name = 'roboport', position = {-6, -6}, force = force})
    local requester = assert(surface.create_entity{name = 'requester-chest', position = {6.5, -3.5}, force = force})
    local crate = assert(surface.create_entity{name = 'wooden-chest', position = {8.5, -6.5}, force = force})
    empty_items()
    carried.insert{name = 'construction-robot', count = 10}
    carried.insert{name = 'repair-pack', count = 20}
    local function give(item, count, inventory_name)
      return ok('transfer', {entity = 'roboport', position = roboport.position, inventory = inventory_name,
        direction = 'give', item = item, count = count})
    end
    eq(give('construction-robot', 10, 'robots').count, 10)
    eq(give('repair-pack', 20, 'materials').count, 20)
    local machine = ok('inspect_machine', {name = 'roboport', position = roboport.position})
    eq(machine.inventory[1].name, 'construction-robot'); eq(machine.ammo[1].name, 'repair-pack')

    local bot = ok('set_bot_requests', {requests = {{item = 'iron-plate', count = 10}}})
    eq(#bot.requests, 1); eq(bot.requests[1].item, 'iron-plate'); eq(bot.requests[1].count, 10)
    local chest = ok('set_chest_requests', {name = 'requester-chest', position = requester.position,
      requests = {{item = 'copper-plate', count = 30}, {item = 'iron-gear-wheel', count = 5}}})
    eq(#chest.requests, 2); eq(chest.requests[2].item, 'iron-gear-wheel')
    eq(requester.get_requester_point().get_section(1).get_slot(1).min, 30)
    reject('invalid_target', 'set_chest_requests', {name = 'wooden-chest', position = crate.position,
      requests = {{item = 'iron-plate', count = 1}}})

    local network = ok('inspect_logistics', {position = roboport.position})
    eq(network.covered, true); eq(network.roboports, 1); eq(network.construction_robots, 10)
    eq(#network.requests, 1); eq(network.requests[1].item, 'iron-plate')
    eq(ok('inspect_logistics', {position = {x = 40, y = 40}}).covered, false)

    local ghost = ok('place_ghost', {name = 'iron-chest', position = {x = -3.5, y = -9.5}, direction = 'north'})
    eq(ghost.name, 'iron-chest')
    local ghosts = surface.find_entities_filtered{name = 'entity-ghost', position = {-3.5, -9.5}}
    eq(#ghosts, 1); eq(ghosts[1].ghost_name, 'iron-chest')
    reject('blocked', 'place_ghost', {name = 'iron-chest', position = roboport.position, direction = 'north'})

    eq(ok('order_deconstruction', {name = 'wooden-chest', position = crate.position, cancel = false}).marked, true)
    assert(crate.to_be_deconstructed())
    eq(ok('order_deconstruction', {name = 'wooden-chest', position = crate.position, cancel = true}).marked, false)
    ghosts[1].destroy(); roboport.destroy(); requester.destroy(); crate.destroy()
    empty_items()
  end)
  test('oil-infrastructure-through-effects', function()
    local surface, force = actor.surface, actor.force
    actor.teleport({-5, -10})
    empty_items()
    local oil = assert(surface.create_entity{name = 'crude-oil', position = {-9.5, -12.5}, amount = 300000})
    for name, n in pairs{pumpjack = 1, ['oil-refinery'] = 1, pipe = 2, ['pipe-to-ground'] = 2, ['storage-tank'] = 1} do
      carried.insert{name = name, count = n}
    end
    force.recipes['basic-oil-processing'].enabled = true
    -- Build is covered by its own typed tests; here it only constructs the layout.
    local function build(item, x, y, direction)
      local r = remote.call('bot', 'request', {method = 'build', bot = 'default',
        args = {item = item, position = {x = x, y = y}, direction = direction}})
      assert(r.ok, item .. ': ' .. helpers.table_to_json(r))
      return r.data
    end
    build('pumpjack', -9.5, -12.5, 'east')
    build('oil-refinery', 0.5, -12.5, 'north')
    build('pipe', -7.5, -12.5, 'north'); build('pipe', -6.5, -12.5, 'north')
    build('pipe-to-ground', -5.5, -12.5, 'west'); build('pipe-to-ground', -2.5, -15.5, 'east')
    build('storage-tank', -1.5, -6.5, 'north')
    local refinery = surface.find_entity('oil-refinery', {0.5, -12.5})
    set(refinery, 'basic-oil-processing')
    local tank = surface.find_entity('storage-tank', {-1.5, -6.5})
    eq(tank.insert_fluid{name = 'water', amount = 1000}, 1000)

    local fluids = ok('inspect_fluids', {position = {x = -5, y = -12}, radius = 8})
    local by_name = {}
    for _, e in ipairs(fluids.entities) do by_name[e.name] = (by_name[e.name] or 0) + 1 end
    eq(by_name.pumpjack, 1); eq(by_name['oil-refinery'], 1); eq(by_name.pipe, 2)
    eq(by_name['pipe-to-ground'], 2); eq(by_name['storage-tank'], 1)
    for _, e in ipairs(fluids.entities) do
      if e.name == 'storage-tank' then eq(e.fluids[1].name, 'water'); eq(e.fluids[1].amount, 1000) end
      if e.name == 'pumpjack' then eq(e.status, 'no_power') end
    end
    assert(oil.valid)
    for _, e in pairs(surface.find_entities_filtered{area = {{-12, -16}, {4, -4}}, force = force}) do
      if e.type ~= 'character' then e.destroy() end
    end
    oil.destroy(); empty_items(); actor.teleport({0, 0})
  end)
  test('production-and-map-overview', function()
    -- Flows commit at the end of the tick; production-flow-statistics reads them later.
    local stats = game.forces.player.get_item_production_statistics(game.surfaces.nauvis)
    stats.on_flow('iron-plate', 60); stats.on_flow('iron-plate', -20)
    local production = ok('inspect_production', {window = '1m'})
    eq(production.window, '1m'); eq(production.ticks, 3600)
    for _, item in ipairs(production.items) do
      assert(item.produced >= 0 and item.consumed >= 0 and item.produced + item.consumed > 0)
    end
    for _, window in ipairs{'10m', '1h'} do eq(ok('inspect_production', {window = window}).window, window) end
    -- The typed host rejects these before Lua, so they are checked natively only.
    local function native_reject(method, args)
      local response = remote.call('bot', 'request', {method = method, args = args, bot = 'default'})
      eq(response.ok, false); eq(response.error.code, 'invalid_argument')
    end
    native_reject('inspect_production', {window = '5m'})
    local map = ok('inspect_map', {radius = 16})
    eq(map.cell, 1); eq(#map.rows, 32); eq(#map.rows[1], 32)
    local function at(p)
      local row = map.rows[math.floor(p.y) - map.y + 1]
      local x = math.floor(p.x) - map.x + 1
      return row:sub(x, x)
    end
    eq(at(actor.position), '@'); eq(at(chest.position), 'c'); eq(at(assembler2.position), 'm')
    native_reject('inspect_map', {radius = 129})
  end)
end

local mining, mining_index = nil, 0
local combat
local function begin_combat()
  current = 'native-character-combat'
  actor.teleport({20,18})
  local guns = actor.get_inventory(defines.inventory.character_guns)
  local ammo = actor.get_inventory(defines.inventory.character_ammo)
  guns.clear(); ammo.clear()
  local target = assert(actor.surface.create_entity{name='small-biter',position={25,18},force='enemy'})
  local envelope = {method='attack',bot='default',args={unit_number=target.unit_number,gun_slot=1,ticks=180}}
  local denied = remote.call('bot','request',envelope)
  eq(denied.ok,false); eq(denied.error.code,'no_weapon')
  guns[1].set_stack{name='pistol',count=1}
  denied = remote.call('bot','request',envelope)
  eq(denied.ok,false); eq(denied.error.code,'no_ammo')
  ammo[1].set_stack{name='firearm-magazine',count=3}
  local observation = remote.call('bot','request',{method='inspect_combat',bot='default',args={radius=16}})
  assert(observation.ok,helpers.table_to_json(observation))
  local response = remote.call('bot','request',envelope)
  assert(response.ok,helpers.table_to_json(response))
  combat = {target=target,request=envelope,response=response,observation=observation}
  return true
end
local function begin_fractional_mining()
  mining_index = mining_index + 1
  local name = ({'dead-dry-hairy-tree', 'tree-09'})[mining_index]
  if not name then
    completed[#completed + 1] = 'fractional-tree-mining'
    return begin_combat()
  end
  current = 'fractional-tree-mining'
  actor.teleport({20,18})
  local tree = assert(actor.surface.create_entity{name=name, position={20.8125,20.3125}, force='neutral'})
  local args = {name=name, position={x=21,y=20.5}, timeout_ticks=300}
  local envelope = {method='mine_object',args=args,bot='default'}
  local response = remote.call('bot','request',envelope)
  assert(response.ok, helpers.table_to_json(response))
  mining = {tree=tree, request=envelope, response=response, initial=actor.get_item_count('wood')}
  return true
end
local function finish_suite(passed, error_message)
  storage.native_tests_finished = true
  local result = {suite = 'effectorio-native-tests/v1', passed = passed,
    completed = completed, current = current, error = passed and '' or tostring(error_message)}
  helpers.write_file('native-results.json', helpers.table_to_json(result), false)
  log('EFFECTORIO_NATIVE_RESULT ' .. helpers.table_to_json(result))
  script.finish_test(passed)
end
script.on_event(defines.events.on_tick, function()
  if storage.native_tests_finished then return end
  local passed, done = pcall(function()
    if not storage.native_tests_started then
      storage.native_tests_started = true
      run()
      return not begin_fractional_mining()
    end
    if combat then
      if combat.cancel_action then
        if game.tick - combat.cancel_tick < 5 then return false end
        local stopped=remote.call('bot','request',{method='stop',bot='default',args={}}); assert(stopped.ok)
        eq(actor.shooting_state.state,defines.shooting.not_shooting)
        local terminal=remote.call('bot','request',{method='action',bot='default',args={id=combat.cancel_action}})
        eq(terminal.data.status,'cancelled')
        combat.cancel_target.destroy()
        completed[#completed+1]='native-character-combat'
        test('production-flow-statistics', function()
          for _, window in ipairs{'1m', '10m', '1h'} do
            local items = ok('inspect_production', {window = window}).items
            eq(#items, 1); eq(items[1].name, 'iron-plate')
            eq(items[1].produced, 60); eq(items[1].consumed, 20)
          end
        end)
        return true
      end
      local response = remote.call('bot','request',{method='action',args={id=combat.response.data.id},bot='default'})
      assert(response.ok,helpers.table_to_json(response))
      if response.data.status=='running' then return false end
      eq(response.data.status,'completed')
      assert(response.data.count>0,'real ammunition must be consumed')
      assert(not combat.target.valid,'native weapon damage must kill the fixture biter')
      eq(response.data.target_gone,true)
      eq(actor.shooting_state.state,defines.shooting.not_shooting)
      helpers.write_file('native-combat.json',helpers.table_to_json{request=combat.request,response=combat.response,terminal=response,observation=combat.observation},false)
      local other = assert(actor.surface.create_entity{name='big-biter',position={25,18},force='enemy'})
      local burst=remote.call('bot','request',{method='attack',bot='default',args={unit_number=other.unit_number,gun_slot=1,ticks=300}})
      assert(burst.ok)
      combat.cancel_action,combat.cancel_target,combat.cancel_tick = burst.data.id,other,game.tick
      return false
    end
    local response = remote.call('bot','request',{method='action',args={id=mining.response.data.id},bot='default'})
    assert(response.ok, helpers.table_to_json(response))
    if response.data.status == 'running' then return false end
    eq(response.data.status, 'completed')
    eq(response.data.count, 1)
    assert(not mining.tree.valid, 'tree must actually be mined')
    assert(actor.get_item_count('wood') > mining.initial, 'mining must yield real wood')
    helpers.write_file('native-mining.jsonl', helpers.table_to_json{request=mining.request,response=mining.response,terminal=response} .. '\n', true)
    return not begin_fractional_mining()
  end)
  if not passed then finish_suite(false, done)
  elseif done then finish_suite(true, '') end
end)
