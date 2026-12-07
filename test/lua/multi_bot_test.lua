-- Isolated named-character tests; no server or gameplay fixtures.
package.path = 'mods/effectorio/?.lua;' .. package.path
package.loaded.expansion = {register = function() end}
defines = {direction = {north=0,northeast=2,east=4,southeast=6,south=8,southwest=10,west=12,northwest=14},
  entity_status = {}, events = {on_tick=1}, inventory = {}}
local tick, request, init, configuration_changed
script = {active_mods={base='2.1.24'}, on_init=function(fn) init=fn end,
  on_configuration_changed=function(fn) configuration_changed=fn end,
  on_event=function(_,fn) tick=fn end}
remote = {add_interface=function(_,i) request=i.request end}
storage, prototypes = {}, {item={},entity={}}
local surface, force, created = {name='nauvis',valid=true}, {}, 0
local function character(x,y)
  local items = {}
  return {valid=true,position={x=x,y=y},surface=surface,force=force,health=250,
    test_items=items,
    clear_selected_entity=function() end,
    get_main_inventory=function() return {get_contents=function() return items end} end}
end
surface.find_non_colliding_position=function(_,p) return p end
surface.create_entity=function(spec) created=created+1; return character(spec.position.x,spec.position.y) end
surface.find_entities_filtered=function() return {} end
game = {tick=100,surfaces={nauvis=surface},forces={player=force},speed=1,connected_players={}}
local legacy = {sequence=7,actions={},character=character(1,2)}
dofile('mods/effectorio/control.lua')
init()
local named = {sequence=4,actions={},character=character(3,4)}
storage._migrated = {['factorio-control']={bot=legacy,bots={default=legacy,existing=named}}}
configuration_changed()
assert(storage.bots.default==legacy and storage.bot==legacy)
assert(storage.bots.existing==named and storage._migrated['factorio-control']==nil)
configuration_changed()
local function call(bot,method,args) return request{bot=bot,method=method,args=args or {}} end
local function ok(bot,method,args)
  local r=call(bot,method,args); assert(r.ok, r.error and r.error.message); return r.data
end
local function denied(code,bot,method,args)
  local r=call(bot,method,args); assert(not r.ok and r.error.code==code, code)
end
-- Old requests and explicit default name address the same existing actor.
assert(ok(nil,'spawn').existing and ok('default','spawn').existing and created==0)
assert(ok(nil,'inspect').position.x==1)
assert(ok('existing','inspect').position.x==3)
-- Unknown inspection never spawns; invalid names never allocate registry entries.
denied('unknown_bot','missing','inspect')
for _,n in ipairs({'','Bad','a.b','a/b',string.rep('a',33)}) do denied('invalid_bot',n,'spawn') end
denied('invalid_bot',false,'spawn')
denied('invalid_argument','failed','spawn',{position={x=0/0,y=0}})
assert(storage.bots.failed==nil)
assert(not ok('mining','spawn',{position={x=10,y=20}}).existing)
assert(not ok('lights','spawn',{position={x=30,y=40}}).existing)
assert(created==2 and next(ok('mining','inspect').inventory)==nil)
assert(ok('mining','spawn').existing and created==2)
assert(storage.bots.mining.character~=storage.bots.lights.character)
storage.bots.mining.character.test_items[1]={name='iron-ore',quality='normal',count=8}
storage.bots.lights.character.test_items[1]={name='transport-belt',quality='normal',count=3}
-- IDs are scoped to actors: both get ID 1, with different target/state.
local a=ok('mining','walk_to',{position={x=11,y=20},timeout_ticks=30})
local b=ok('lights','walk_to',{position={x=30,y=41},timeout_ticks=30})
assert(a.id==1 and b.id==1)
assert(ok('mining','inspect').inventory[1].name=='iron-ore')
assert(ok('lights','inspect').inventory[1].name=='transport-belt')
denied('busy','mining','walk_to',{position={x=12,y=20}})
assert(ok(nil,'inspect').active_action==nil)
game.tick=101; tick()
assert(storage.bots.mining.character.walking_state.direction==defines.direction.east)
assert(storage.bots.lights.character.walking_state.direction==defines.direction.south)
ok('mining','stop')
assert(ok('mining','action',{id=1}).status=='cancelled')
assert(ok('lights','action',{id=1}).status=='running')
assert(storage.bots.lights.character.walking_state.walking)
-- One bot's death fails only its action. Another completes in the same tick.
ok('mining','walk_to',{position={x=12,y=20},timeout_ticks=30})
storage.bots.mining.character.valid=false
storage.bots.lights.character.position={x=30,y=41}
game.tick=102; tick()
assert(ok('mining','action',{id=2}).error.code=='character_lost')
assert(ok('lights','action',{id=1}).status=='completed')
-- Respawn is empty and retains this actor's action sequence/history.
assert(not ok('mining','spawn',{position={x=10,y=20}}).existing)
assert(next(ok('mining','inspect').inventory)==nil)
assert(ok('mining','walk_to',{position={x=11,y=20},timeout_ticks=1}).id==3)
game.tick=103; tick()
assert(ok('mining','action',{id=3}).error.code=='timeout')
-- Error handling restores default request context; inspections remain isolated.
denied('unknown_action','lights','action',{id=999})
assert(ok(nil,'inspect').position.x==1)
-- Hard cap bounds per-tick work, including the migrated default character.
for i=1,4 do ok('extra'..i,'spawn',{position={x=i,y=0}}) end
denied('bot_limit','overflow','spawn',{position={x=0,y=0}})
assert(storage.bots.overflow==nil)
-- A dead character keeps read-only inspections at its last known position.
local queried
surface.find_entities_filtered=function(f) queried=f; return {} end
prototypes.entity['iron-ore']={}
ok('extra1','inspect')
storage.bots.extra1.character.position={x=50,y=60}
ok('extra1','walk_to',{position={x=51,y=60},timeout_ticks=30})
game.tick=200; tick()
storage.bots.extra1.character.valid=false
local r=call('extra1','inspect')
assert(not r.ok and r.error.code=='no_character')
assert(r.error.message:find('x=50.0, y=60.0 (last known position)',1,true), r.error.message)
assert(#ok('extra1','inspect_resources',{name='iron-ore',radius=8}).entities==0)
assert(queried.position.x==50 and queried.position.y==60 and queried.radius==8)
local combat=ok('extra1','inspect_combat',{radius=16})
assert(combat.health==0 and combat.selected_gun_slot==0 and #combat.enemies==0)
assert(queried.position.x==50 and queried.force=='enemy')
ok('extra1','tick')
denied('no_character','extra1','walk_to',{position={x=52,y=60}})
denied('no_character','extra1','inspect_equipment')
-- Without any sighting, observe from the player force's spawn position.
force.get_spawn_position=function(s) assert(s==surface); return {x=1,y=2} end
storage.bots.extra2.character.valid=false
storage.bots.extra2.last_seen=nil
r=call('extra2','inspect')
assert(r.error.message:find('x=1.0, y=2.0 (force spawn position)',1,true), r.error.message)
ok('extra2','inspect_combat',{radius=4})
assert(queried.position.x==1 and queried.position.y==2)
-- Simulate a mod reload/save load: registry and legacy character stay identical.
local saved=storage.bots
dofile('mods/effectorio/control.lua')
assert(ok('lights','spawn').existing)
assert(storage.bots==saved and storage.bots.default==legacy)
print('multi_bot_test: passed')
