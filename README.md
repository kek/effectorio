# Effectorio

Effectorio lets scripts and AI agents play Factorio by controlling a character
on a headless server. A program can inspect a factory, decide what to do next,
and walk, mine, craft, build, or move items. The character uses its own inventory
and produces goods with Factorio machinery.

For example, an agent can inspect a stalled iron line, discover that its furnace
is out of fuel, mine and deliver coal, then check that the furnace produces fresh
plates. In one completed build, belts and inserters took over fuel delivery and
kept [four iron lanes running](scenarios/iron-pipeline/refuel/README.md).

## How it works

1. **Write an EYG program.** A person or agent writes a small program that calls
   named operations such as `InspectEntity` or `Transfer`. In EYG, these calls
   are called *effects*.
2. **Run it through the Elixir host.** The host type-checks the program and
   checks which effects it may call. It sends requests to Factorio over RCON
   and records the requests and results in a trace.
3. **Act in Factorio.** A Lua mod manages the character and carries out the
   requested operations. The program can use the results to decide what to do
   next. Walking follows supplied waypoints, so the program chooses the route.

The host bounds execution time and effect calls. If a connection drops during
an action, the trace and a fresh inspection help establish what happened before
the next action. Separate named characters can work in the same world and share
its machines, resources, and research.

## Try a read-only program

Effectorio is a working prototype targeting **Factorio 2.1.25**. Follow the
[local setup guide](docs/running-effectorio.md#run-locally) to install the Linux
headless server and build the project with Elixir, OTP, and Gleam.

**Use a separate save.** Effectorio uses Lua console access, which permanently
disables achievements in that save, even if your first program is read-only.
See the [first-run confirmation](docs/running-effectorio.md#achievement-confirmation).

With the server running and `FACTORIO_RCON_PASSWORD` exported, run the
simulation check from the checkout root.

```sh
mix effectorio.eyg --effects InspectSimulation scenarios/simulation.eyg
```

The program reports the game version, tick, speed, pause flag, and connected
player count. It can run before a character exists. For agent-driven play, the
[Pi integration](integrations/pi/README.md) exposes one tool for running EYG
programs and handles credentials, effect permissions, and traces.

## Explore the project

- [Fresh-world build](scenarios/fresh-base/README.md) documents how a new base
  grew into iron production, steam power, and armed defenses.
- [Factorio gameplay skill](skills/factorio/SKILL.md) covers the agent workflow,
  effect discovery, and recovery after an uncertain action.
- [Controller dashboard](integrations/pi/README.md#browser-dashboard) starts a
  Pi run and shows EYG results, errors, programs, and traces as calls complete.
- [Design](DESIGN.md#eyg-effect-boundary) describes how the evaluator, host, and
  mod exchange typed requests and results.
- [Running Effectorio](docs/running-effectorio.md) covers installation, server
  controls, program options, and testing. The [offline engine test guide](docs/headless-tests.md)
  explains how to test the mod in a disposable world.
