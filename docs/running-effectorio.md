# Running Effectorio

## Run locally

You need the Factorio **2.1.25** Linux headless distribution unpacked into
`factorio/`, Elixir 1.18+ with OTP 27+, and `gleam` on `PATH`. The build uses
`mix_gleam` to compile the Gleam sources in the EYG Hex dependencies pinned in
`mix.lock`.

```sh
mix archive.install hex mix_gleam
mix deps.get
mix compile
```

With Nix, `nix develop` provides Elixir, OTP, Gleam, and rebar3. It also keeps
Mix and Hex state in `.nix-mix/` and `.nix-hex/` in the checkout, so run
`mix local.hex --force` and the `mix_gleam` install once inside the shell. On
x86_64 Linux, `nix build .#factorio-headless` builds the pinned server
distribution.

Factorio provides a headless server only for x86_64 Linux. Download it and
unpack it at the checkout root to create `factorio/`.

```sh
curl -fL -o factorio-headless.tar.xz https://factorio.com/get-download/2.1.25/headless/linux64
tar -xJf factorio-headless.tar.xz
```

On other hosts, such as Apple Silicon macOS, `scripts/server` runs that same
distribution in a `linux/amd64` Docker container. It publishes RCON on
`127.0.0.1:27015` and keeps stdin attached for `/quit`. Pull the base image once.
Set `FACTORIO_DOCKER_IMAGE` to use a different image, or set `FACTORIO_DOCKER=1`
to use the container on Linux too.

```sh
docker pull --platform linux/amd64 debian:bookworm-slim
```

Create a separate save if needed. The server starts
`factorio/saves/my-save.zip` unless you choose another save at startup.

```sh
mkdir -p factorio/saves
(cd factorio && ./bin/x64/factorio --create ./saves/my-save.zip)
```

Export `FACTORIO_RCON_PASSWORD` in both the server and program runner's
shells. If you keep the password in a trusted local `.envrc`, load it with
exported assignments.

```sh
set -a
source .envrc
set +a
```

Start the server from the checkout root.

```sh
mix effectorio.server
```

The launcher links `mods/effectorio` into `factorio/mods` and starts the game
using `server-settings.json`, which keeps ticks advancing with no connected
players. If the mod was previously disabled, enable its ID, `effectorio`, in
`factorio/mods/mod-list.json` before starting. Keep the game distribution, saves,
and credentials local.

The same command opens the controller dashboard at <http://127.0.0.1:4000>.
Use `--web-port PORT` to choose a different local port.

The dashboard listens on localhost only and rejects other host names. To open
it from another device on your tailnet, proxy it with `tailscale serve` and name
the machine's tailnet host with `--web-host`. Anyone who can reach that host can
start and stop controllers, so do not expose it with Funnel.

```sh
tailscale serve --bg --https=443 http://127.0.0.1:4000
mix effectorio.server --web-host machine.tailnet.ts.net
```

To run a different save, put it in `factorio/saves/` and give its name
without `.zip`. Restarts reload the same save, and Factorio saves back to it on
quit. Autosaves (`_autosaveN.zip`) are shared by every save, so do not rely on
them to tell games apart.

```sh
mix effectorio.server --save small-base
```

Open the dashboard and start a Pi controller there when you want it to play.
Alongside the controller it shows item production per minute over the last
1 minute, 10 minutes or hour, and a schematic map of the base around the bot.
It polls both every 15 seconds through the read-only `InspectProduction` and
`InspectMap` EYG effects, so it needs `FACTORIO_RCON_PASSWORD` in the
launcher's environment. The launch form remembers the objective, rounds, and bot you last started with
(in `tmp/effectorio-dashboard/last-launch.json`), so you can refine the previous
objective instead of retyping it.

RCON uses TCP port 27015 and is unencrypted. Keep it on localhost or a trusted
private network. Factorio multiplayer uses UDP port 34197 by default.

### Achievement confirmation

Lua console access permanently disables achievements in the save. If Factorio
asks for confirmation, explicitly agree to this change before running the
following command.

```sh
mix effectorio.eyg --effects ConfirmLuaConsole --confirm-achievements scenarios/confirm-lua-console.eyg
```

The setup effect sends two identical fixed print commands over a dedicated
connection. Both the explicit grant and the consent flag are required.

### Upgrade a save from an earlier mod name

Stop the old server and back up the save. In the same load, disable the old mod
(`factorio-control` or `dark-factorio`) and enable `effectorio` so Factorio can
transfer the bot registry, character and inventory references, and action
history. Start the save with `mix effectorio.server`.

### Join from a graphical client

Install the same Effectorio mod revision in the client's write-data mod
directory, usually `~/.factorio/mods/effectorio` on Linux. Match the server's
game version and enabled official mods, then connect to the multiplayer
endpoint. This unpublished mod needs a local installation on both sides.

## Save, restart, or stop the server

In the terminal running `mix effectorio.server`, type `q` then Enter to save
and quit or `r` then Enter to save and restart. The same Elixir `Port` owner
waits for a clean exit before starting the server again. The dashboard stays
online during `r` and closes when the combined launcher quits. SIGTERM sent to
the Mix owner requests a graceful shutdown. Keep one server owner per save and
confirm that it saved and exited before replacing it.

A restart reloads Lua code from the linked mod. Changes to the Elixir launcher
require quitting and starting a new Mix process. A shutdown timeout leaves
ownership intact so you can inspect the logs and explicitly retry. EOF leaves
the server running, and a forced process exit can interrupt a save. See the
[server lifecycle design](../DESIGN.md#server-and-transport) for details.

To manage the server from `iex -S mix`, use the same lifecycle API.

```elixir
{:ok, server} = Effectorio.Server.start_link()
Effectorio.Server.await_ready(server)
Effectorio.Server.status(server)
Effectorio.Server.restart(server)
Effectorio.Server.stop(server)
```

## Run EYG programs

```sh
mix effectorio.eyg --effects InspectSimulation scenarios/simulation.eyg
```

Pass `--effects` to grant only the operations a program needs. A program can
call `DescribeEffect` when granted to discover the host's schemas. The
[effect boundary](../DESIGN.md#eyg-effect-boundary) and
[factory expansion effects](expansion-effects.md) document the implementation.

| Option | Purpose |
| --- | --- |
| `--host HOST`, `--port PORT` | Select the RCON endpoint. Defaults to `localhost:27015`. |
| `--bot NAME` | Bind the run to a named character. Defaults to `default`. |
| `--timeout MS` | Set the run deadline. Defaults to 300,000 ms, with a maximum of 600,000 ms. |
| `--max-effects N` | Set the effect budget. The default and maximum are 100. |
| `--trace PATH` | Write the private, newline-delimited JSON trace to a new file. By default the runner prints the generated path. |

The server supports up to eight named characters. Names match
`[a-z][a-z0-9_-]{0,31}`. To create a character, explicitly grant `SpawnBot` and
supply a surveyed position in integer half tiles. It creates an empty
character. Use one controller per character and coordinate access to shared
machines and inventories.

Keep each program and checkout revision with its trace. For actions that span
multiple ticks, the trace records game acceptance separately from completion.
If a reply is lost or an action partly completes, check the trace and inspect
the same character, action, and affected entities before issuing another
mutation. The [gameplay skill](../skills/factorio/SKILL.md#recover-without-duplicate-mutations)
covers recovery in detail.

### Save-specific examples

The [fresh-world record](../scenarios/fresh-base/README.md) and the archived
[iron pipeline](../scenarios/iron-pipeline),
[coal supply](../scenarios/iron-pipeline/refuel/README.md), and
[workshop expansion](../scenarios/expansion/README.md) document built factories.
The construction programs assume specific saves, layouts, and inventories.
Start with the documented inspections before using them in a playing world.

## Test locally

```sh
mix test
mix test --include headless test/headless_test.exs
lua test/lua/crafting_test.lua
```

`mix test` requires no Factorio installation. The opt-in
[headless suite](headless-tests.md) uses Factorio 2.1.25 to test the native mod in
an offline disposable world and replays its receipts through typed EYG. The
crafting test uses Lua 5.4. The separate legacy `live` test grants fixtures on
its target server, so keep it away from playing saves.
