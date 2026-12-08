defmodule Effectorio.Eyg.Expansion do
  @moduledoc "Bounded infrastructure, research and terrain effects; no administrator operations."
  defp scalar(kind), do: %{"kind" => kind}
  defp record(fields), do: %{"kind" => "record", "fields" => Map.new(fields)}
  defp list(item), do: %{"kind" => "list", "items" => item}
  defp contract(argument, result), do: %{"argument" => argument, "result" => result}

  def contracts do
    int = scalar("integer")
    text = scalar("string")
    bool = scalar("boolean")
    position = record(x2: int, y2: int)
    stack = record(name: text, quality: text, count: int)
    receipt = record(tick: int, count: int, action_id: int)

    %{
      "InspectArea" =>
        contract(
          record(position: position, radius: int),
          record(
            tick: int,
            tiles: list(record(name: text, x: int, y: int, water: bool)),
            entities:
              list(
                record(
                  name: text,
                  type: text,
                  x_milli: int,
                  y_milli: int,
                  force: text,
                  health_milli: int,
                  max_health_milli: int
                )
              ),
            truncated: bool,
            tiles_complete: bool
          )
        ),
      "InspectTransport" =>
        contract(
          record(name: text, position: position),
          record(
            tick: int,
            name: text,
            x_milli: int,
            y_milli: int,
            direction: int,
            lanes: list(record(index: int, items: list(stack)))
          )
        ),
      "InspectWater" =>
        contract(
          record(radius: int),
          record(tick: int, tiles: list(record(name: text, x: int, y: int)), truncated: bool)
        ),
      "SetBotRequests" =>
        contract(
          record(requests: list(record(item: text, count: int))),
          record(tick: int, requests: list(record(item: text, count: int)))
        ),
      "SetChestRequests" =>
        contract(
          record(name: text, position: position, requests: list(record(item: text, count: int))),
          record(tick: int, requests: list(record(item: text, count: int)))
        ),
      "InspectLogistics" =>
        contract(
          record(position: position),
          record(
            tick: int,
            covered: bool,
            roboports: int,
            construction_robots: int,
            construction_available: int,
            logistic_robots: int,
            logistic_available: int,
            items: list(stack),
            truncated: bool,
            requests: list(record(item: text, count: int))
          )
        ),
      "PlaceGhost" =>
        contract(
          record(name: text, position: position, direction: text),
          record(tick: int, name: text, x_milli: int, y_milli: int)
        ),
      "OrderDeconstruction" =>
        contract(
          record(name: text, position: position, cancel: bool),
          record(tick: int, name: text, x_milli: int, y_milli: int, marked: bool)
        ),
      "InspectProduction" =>
        contract(
          record(window: text),
          record(
            tick: int,
            window: text,
            ticks: int,
            items: list(record(name: text, produced: int, consumed: int)),
            truncated: bool
          )
        ),
      "InspectFluids" =>
        contract(
          record(position: position, radius: int),
          record(
            tick: int,
            entities:
              list(
                record(
                  name: text,
                  x_milli: int,
                  y_milli: int,
                  status: text,
                  fluids: list(record(name: text, amount_milli: int, temperature_milli: int))
                )
              ),
            truncated: bool
          )
        ),
      "InspectMap" =>
        contract(
          record(radius: int),
          record(tick: int, x: int, y: int, cell: int, rows: list(text), truncated: bool)
        ),
      "InspectTechnology" =>
        contract(
          record(name: text),
          record(
            tick: int,
            technology:
              record(
                name: text,
                enabled: bool,
                researched: bool,
                current: bool,
                progress_milli: int,
                prerequisites: list(record(name: text, researched: bool)),
                count: int,
                time_milli: int,
                ingredients: list(record(name: text, amount_milli: int)),
                trigger_type: text,
                trigger_item: text,
                trigger_entity: text,
                trigger_count: int
              )
          )
        ),
      "InspectMachine" =>
        contract(
          record(name: text, position: position),
          record(
            tick: int,
            machine:
              record(
                name: text,
                type: text,
                x_milli: int,
                y_milli: int,
                status: text,
                health_milli: int,
                max_health_milli: int,
                energy_joules: int,
                network_id: int,
                recipe: text,
                fuel: list(stack),
                input: list(stack),
                output: list(stack),
                ammo: list(stack),
                inventory: list(stack),
                modules: list(stack),
                fluids: list(record(name: text, amount_milli: int, temperature_milli: int))
              )
          )
        ),
      "SpawnBot" =>
        contract(
          record(position: position),
          record(tick: int, x_milli: int, y_milli: int, existing: bool)
        ),
      "Research" => contract(record(name: text), receipt),
      "SetChestLimit" => contract(record(name: text, position: position, slots: int), receipt),
      "BuildUnderground" =>
        contract(record(position: position, direction: text, end_type: text), receipt),
      "SetRecipe" => contract(record(name: text, position: position, recipe: text), receipt),
      "ConnectPower" => contract(record(from: position, to: position), receipt),
      "MineObject" =>
        contract(record(name: text, position: position, timeout_ticks: int), receipt),
      "HandCraft" => contract(record(recipe: text, count: int, timeout_ticks: int), receipt)
    }
  end

  def handle("InspectArea", %{"position" => pos, "radius" => radius}, call, _)
      when is_integer(radius) and radius in 1..8 do
    with {:ok, pos} <- position(pos),
         {:ok, r} <- invoke(call, :inspect_area, %{"position" => pos, "radius" => radius}) do
      d = r["data"]

      {:ok,
       %{
         "tick" => r["tick"],
         "truncated" => d["truncated"] == true,
         "tiles_complete" =>
           length(collection(d["tiles"])) == (2 * radius + 1) * (2 * radius + 1),
         "tiles" =>
           Enum.map(collection(d["tiles"]), fn t ->
             %{
               "name" => t["name"],
               "x" => round(t["position"]["x"]),
               "y" => round(t["position"]["y"]),
               "water" => t["water"] == true
             }
           end),
         "entities" =>
           Enum.map(collection(d["entities"]), fn e ->
             %{
               "name" => e["name"],
               "type" => e["type"],
               "x_milli" => milli(e["position"]["x"]),
               "y_milli" => milli(e["position"]["y"]),
               "force" => e["force"] || "",
               "health_milli" => milli(e["health"]),
               "max_health_milli" => milli(e["max_health"])
             }
           end)
       }}
    end
  end

  def handle("InspectTransport", %{"name" => name, "position" => pos}, call, _) do
    with :ok <- name(name),
         {:ok, pos} <- position(pos),
         {:ok, r} <- invoke(call, :inspect_transport, %{"name" => name, "position" => pos}) do
      t = r["data"]

      {:ok,
       %{
         "tick" => r["tick"],
         "name" => t["name"],
         "x_milli" => milli(t["position"]["x"]),
         "y_milli" => milli(t["position"]["y"]),
         "direction" => t["direction"],
         "lanes" =>
           Enum.map(collection(t["lanes"]), fn lane ->
             %{"index" => lane["index"], "items" => stacks(lane["items"])}
           end)
       }}
    end
  end

  def handle("InspectWater", %{"radius" => radius}, call, _)
      when is_integer(radius) and radius in 1..64 do
    with {:ok, r} <- invoke(call, :inspect_water, %{"radius" => radius}) do
      {:ok,
       %{
         "tick" => r["tick"],
         "truncated" => r["data"]["truncated"] == true,
         "tiles" =>
           Enum.map(collection(r["data"]["tiles"]), fn t ->
             %{
               "name" => t["name"],
               "x" => round(t["position"]["x"]),
               "y" => round(t["position"]["y"])
             }
           end)
       }}
    end
  end

  def handle("SetBotRequests", %{"requests" => requests}, call, _) do
    with {:ok, requests} <- requests(requests),
         {:ok, r} <- invoke(call, :set_bot_requests, %{"requests" => requests}) do
      {:ok, %{"tick" => r["tick"], "requests" => request_list(r["data"]["requests"])}}
    end
  end

  def handle(
        "SetChestRequests",
        %{"name" => name, "position" => pos, "requests" => requests},
        call,
        _
      ) do
    with :ok <- name(name),
         {:ok, pos} <- position(pos),
         {:ok, requests} <- requests(requests),
         {:ok, r} <-
           invoke(call, :set_chest_requests, %{
             "name" => name,
             "position" => pos,
             "requests" => requests
           }) do
      {:ok, %{"tick" => r["tick"], "requests" => request_list(r["data"]["requests"])}}
    end
  end

  def handle("InspectLogistics", %{"position" => pos}, call, _) do
    with {:ok, pos} <- position(pos),
         {:ok, r} <- invoke(call, :inspect_logistics, %{"position" => pos}) do
      d = r["data"]

      {:ok,
       %{
         "tick" => r["tick"],
         "covered" => d["covered"] == true,
         "roboports" => d["roboports"] || 0,
         "construction_robots" => d["construction_robots"] || 0,
         "construction_available" => d["construction_available"] || 0,
         "logistic_robots" => d["logistic_robots"] || 0,
         "logistic_available" => d["logistic_available"] || 0,
         "items" => stacks(d["items"]),
         "truncated" => d["truncated"] == true,
         "requests" => request_list(d["requests"])
       }}
    end
  end

  def handle("PlaceGhost", %{"name" => name, "position" => pos, "direction" => dir}, call, _)
      when dir in ["north", "east", "south", "west"] do
    with :ok <- name(name),
         {:ok, pos} <- position(pos),
         {:ok, r} <-
           invoke(call, :place_ghost, %{"name" => name, "position" => pos, "direction" => dir}) do
      placed(r)
    end
  end

  def handle("PlaceGhost", _, _, _),
    do: {:error, "direction must be north, east, south or west"}

  def handle(
        "OrderDeconstruction",
        %{"name" => name, "position" => pos, "cancel" => cancel},
        call,
        _
      )
      when is_boolean(cancel) do
    with :ok <- name(name),
         {:ok, pos} <- position(pos),
         {:ok, r} <-
           invoke(call, :order_deconstruction, %{
             "name" => name,
             "position" => pos,
             "cancel" => cancel
           }) do
      with {:ok, placed} <- placed(r),
           do: {:ok, Map.put(placed, "marked", r["data"]["marked"] == true)}
    end
  end

  def handle("InspectProduction", %{"window" => window}, call, _)
      when window in ["1m", "10m", "1h"] do
    with {:ok, r} <- invoke(call, :inspect_production, %{"window" => window}) do
      d = r["data"]

      {:ok,
       %{
         "tick" => r["tick"],
         "window" => d["window"],
         "ticks" => d["ticks"],
         "truncated" => d["truncated"] == true,
         "items" =>
           Enum.map(collection(d["items"]), fn i ->
             %{"name" => i["name"], "produced" => i["produced"], "consumed" => i["consumed"]}
           end)
       }}
    end
  end

  def handle("InspectProduction", _, _, _), do: {:error, "window must be 1m, 10m or 1h"}

  def handle("InspectFluids", %{"position" => pos, "radius" => radius}, call, _)
      when is_integer(radius) and radius in 1..8 do
    with {:ok, pos} <- position(pos),
         {:ok, r} <- invoke(call, :inspect_fluids, %{"position" => pos, "radius" => radius}) do
      {:ok,
       %{
         "tick" => r["tick"],
         "truncated" => r["data"]["truncated"] == true,
         "entities" =>
           Enum.map(collection(r["data"]["entities"]), fn e ->
             %{
               "name" => e["name"],
               "x_milli" => milli(e["position"]["x"]),
               "y_milli" => milli(e["position"]["y"]),
               "status" => e["status"] || "",
               "fluids" => fluid_list(e["fluids"])
             }
           end)
       }}
    end
  end

  def handle("InspectFluids", _, _, _), do: {:error, "radius must be an integer 1..8"}

  def handle("InspectMap", %{"radius" => radius}, call, _)
      when is_integer(radius) and radius in 8..128 do
    with {:ok, r} <- invoke(call, :inspect_map, %{"radius" => radius}) do
      d = r["data"]

      {:ok,
       %{
         "tick" => r["tick"],
         "x" => d["x"],
         "y" => d["y"],
         "cell" => d["cell"],
         "rows" => collection(d["rows"]),
         "truncated" => d["truncated"] == true
       }}
    end
  end

  def handle("InspectMap", _, _, _), do: {:error, "radius must be an integer 8..128"}

  def handle("InspectTechnology", %{"name" => name}, call, _) do
    with :ok <- name(name), {:ok, r} <- invoke(call, :inspect_technology, %{"name" => name}) do
      t = r["data"]

      {:ok,
       %{
         "tick" => r["tick"],
         "technology" => %{
           "name" => t["name"],
           "enabled" => t["enabled"] == true,
           "researched" => t["researched"] == true,
           "current" => t["current"] == true,
           "progress_milli" => milli(t["progress"]),
           "prerequisites" =>
             Enum.map(collection(t["prerequisites"]), fn p ->
               %{"name" => p["name"], "researched" => p["researched"] == true}
             end),
           "count" => round(t["count"] || 0),
           "time_milli" => milli(t["energy"]),
           "ingredients" =>
             Enum.map(collection(t["ingredients"]), fn i ->
               %{"name" => i["name"], "amount_milli" => milli(i["amount"])}
             end),
           "trigger_type" => t["trigger_type"] || "",
           "trigger_item" => t["trigger_item"] || "",
           "trigger_entity" => t["trigger_entity"] || "",
           "trigger_count" => round(t["trigger_count"] || 0)
         }
       }}
    end
  end

  def handle("InspectMachine", %{"name" => name, "position" => pos}, call, _) do
    with :ok <- name(name),
         {:ok, pos} <- position(pos),
         {:ok, r} <- invoke(call, :inspect_machine, %{"name" => name, "position" => pos}) do
      m = r["data"]

      {:ok,
       %{
         "tick" => r["tick"],
         "machine" => %{
           "name" => m["name"],
           "type" => m["type"],
           "x_milli" => milli(m["position"]["x"]),
           "y_milli" => milli(m["position"]["y"]),
           "status" => m["status_name"] || "not_applicable",
           "health_milli" => milli(m["health"]),
           "max_health_milli" => milli(m["max_health"]),
           "energy_joules" => round(m["energy"] || 0),
           "network_id" => m["network_id"] || 0,
           "recipe" => m["recipe"] || "",
           "fuel" => stacks(m["fuel"]),
           "input" => stacks(m["input"]),
           "output" => stacks(m["output"]),
           "ammo" => stacks(m["ammo"]),
           "inventory" => stacks(m["inventory"]),
           "modules" => stacks(m["modules"]),
           "fluids" => fluid_list(m["fluids"])
         }
       }}
    end
  end

  def handle("SetChestLimit", %{"name" => name, "position" => pos, "slots" => slots}, call, _)
      when is_integer(slots) and slots in 1..48 do
    with :ok <- name(name),
         {:ok, pos} <- position(pos),
         {:ok, r} <-
           invoke(call, :set_chest_limit, %{"name" => name, "position" => pos, "slots" => slots}),
         do: receipt(r, slots)
  end

  def handle(
        "BuildUnderground",
        %{"position" => pos, "direction" => direction, "end_type" => kind},
        call,
        _
      )
      when direction in ["north", "east", "south", "west"] and kind in ["input", "output"] do
    with {:ok, pos} <- position(pos),
         {:ok, r} <-
           invoke(call, :build_underground, %{
             "position" => pos,
             "direction" => direction,
             "end_type" => kind
           }),
         do: receipt(r, 1)
  end

  def handle("SpawnBot", %{"position" => pos}, call, _) do
    with {:ok, pos} <- position(pos), {:ok, r} <- invoke(call, :spawn, %{"position" => pos}) do
      p = r["data"]["position"]

      {:ok,
       %{
         "tick" => r["tick"],
         "x_milli" => milli(p["x"]),
         "y_milli" => milli(p["y"]),
         "existing" => r["data"]["existing"] == true
       }}
    end
  end

  def handle("Research", %{"name" => name}, call, _) do
    with :ok <- name(name), {:ok, r} <- invoke(call, :research, %{"name" => name}), do: receipt(r)
  end

  def handle("SetRecipe", %{"name" => name, "position" => pos, "recipe" => recipe}, call, _) do
    with :ok <- name(name),
         :ok <- name(recipe),
         {:ok, pos} <- position(pos),
         {:ok, r} <-
           invoke(call, :set_recipe, %{"name" => name, "position" => pos, "recipe" => recipe}),
         do: receipt(r)
  end

  def handle("ConnectPower", %{"from" => from, "to" => to}, call, _) do
    with {:ok, from} <- position(from),
         {:ok, to} <- position(to),
         {:ok, r} <- invoke(call, :connect_power, %{"from" => from, "to" => to}),
         do: receipt(r)
  end

  def handle(
        "MineObject",
        %{"name" => name, "position" => pos, "timeout_ticks" => ticks},
        call,
        await
      )
      when is_integer(ticks) and ticks in 1..3600 do
    with :ok <- name(name),
         {:ok, pos} <- position(pos),
         {:ok, r} <-
           invoke(call, :mine_object, %{
             "name" => name,
             "position" => pos,
             "timeout_ticks" => ticks
           }) do
      id = r["data"]["id"]

      case await.(id) do
        {:ok, %{"ok" => true, "data" => %{"id" => ^id, "status" => "completed"} = data} = done} ->
          receipt(done, data["count"] || 0, id)

        {:ok, %{"ok" => true, "data" => %{"id" => ^id, "status" => status} = data}}
        when status in ["failed", "cancelled"] ->
          {:error, "action #{id} #{status}: #{inspect(data)}"}

        other ->
          {:fatal, {:action_unconfirmed, id, other}}
      end
    end
  end

  def handle(
        "HandCraft",
        %{"recipe" => recipe, "count" => count, "timeout_ticks" => ticks},
        call,
        await
      )
      when is_integer(count) and count in 1..100 and is_integer(ticks) and ticks in 1..3600 do
    with :ok <- name(recipe),
         {:ok, r} <-
           invoke(call, :hand_craft, %{
             "recipe" => recipe,
             "count" => count,
             "timeout_ticks" => ticks
           }) do
      id = r["data"]["id"]

      case await.(id) do
        {:ok, %{"ok" => true, "data" => %{"id" => ^id, "status" => "completed"} = data} = done} ->
          receipt(done, data["count"] || 0, id)

        {:ok, %{"ok" => true, "data" => %{"id" => ^id, "status" => status} = data}}
        when status in ["failed", "cancelled"] ->
          {:error, "action #{id} #{status}: #{inspect(data)}"}

        other ->
          {:fatal, {:action_unconfirmed, id, other}}
      end
    end
  end

  def handle(effect, _, _, _) do
    if Map.has_key?(contracts(), effect),
      do: {:error, "invalid expansion effect arguments"},
      else: :unsupported
  end

  defp invoke(call, method, args) do
    case call.(method, args) do
      {:ok, %{"ok" => true} = r} -> {:ok, r}
      {:ok, %{"ok" => false, "error" => e}} -> {:error, String.slice(inspect(e), 0, 1000)}
      other -> {:fatal, {:game_outcome_unconfirmed, method, other}}
    end
  end

  defp receipt(r, count \\ 0, id \\ 0),
    do: {:ok, %{"tick" => r["tick"], "count" => count, "action_id" => id}}

  defp name(s) when is_binary(s) and byte_size(s) in 1..100, do: :ok
  defp name(_), do: {:error, "name must be 1..100 UTF-8 bytes"}

  defp position(%{"x2" => x, "y2" => y})
       when is_integer(x) and is_integer(y) and abs(x) <= 2_000_000 and abs(y) <= 2_000_000,
       do: {:ok, %{"x" => x / 2, "y" => y / 2}}

  defp position(_), do: {:error, "position requires bounded integer half tiles"}
  defp milli(n), do: round((n || 0) * 1000)
  defp collection(n) when is_list(n), do: n
  defp collection(n) when is_nil(n) or n == %{}, do: []

  defp requests(list) when is_list(list) and length(list) <= 20 do
    if Enum.all?(list, fn r ->
         is_binary(r["item"]) and byte_size(r["item"]) in 1..100 and is_integer(r["count"]) and
           r["count"] in 0..100_000
       end),
       do: {:ok, Enum.map(list, &Map.take(&1, ["item", "count"]))},
       else: {:error, "each request needs an item name and a count of 0..100000"}
  end

  defp requests(_), do: {:error, "requests must be a list of at most 20"}

  defp request_list(n),
    do: Enum.map(collection(n), &%{"item" => &1["item"], "count" => &1["count"] || 0})

  defp placed(r) do
    d = r["data"]

    {:ok,
     %{
       "tick" => r["tick"],
       "name" => d["name"],
       "x_milli" => milli(d["position"]["x"]),
       "y_milli" => milli(d["position"]["y"])
     }}
  end

  defp fluid_list(n) do
    Enum.map(collection(n), fn f ->
      %{
        "name" => f["name"],
        "amount_milli" => milli(f["amount"]),
        "temperature_milli" => milli(f["temperature"])
      }
    end)
  end

  defp stacks(n), do: Enum.map(collection(n), &Map.take(&1, ["name", "quality", "count"]))
end
