defmodule Effectorio.Eyg do
  @moduledoc "Typed EYG gameplay effects backed by the existing Bot API."
  alias Effectorio.{Bot, Eyg.Evaluator}

  defp scalar(kind), do: %{"kind" => kind}
  defp record(fields), do: %{"kind" => "record", "fields" => Map.new(fields)}
  defp list(item), do: %{"kind" => "list", "items" => item}
  defp contract(argument, result), do: %{"argument" => argument, "result" => result}

  def contracts do
    int = scalar("integer")
    text = scalar("string")
    position = record(x2: int, y2: int)
    stack = record(name: text, quality: text, count: int)
    resource = record(name: text, x_milli: int, y_milli: int, amount: int)
    entity = record(name: text, x_milli: int, y_milli: int, amount: int, output: list(stack))

    action =
      record(
        id: int,
        kind: text,
        status: text,
        count: int,
        started_tick: int,
        deadline_tick: int,
        finished_tick: int,
        has_position: scalar("boolean"),
        x_milli: int,
        y_milli: int,
        error_code: text,
        error_message: text
      )

    receipt = record(tick: int, count: int, action_id: int)

    %{
      "ConfirmLuaConsole" =>
        contract(record(confirm: scalar("boolean")), record(confirmed: scalar("boolean"))),
      "Inspect" =>
        contract(
          record(radius: int),
          record(
            tick: int,
            inventory: list(stack),
            entities: list(entity),
            truncated: scalar("boolean")
          )
        ),
      "InspectBot" =>
        contract(
          record([]),
          record(
            tick: int,
            bot:
              record(
                id: text,
                x_milli: int,
                y_milli: int,
                health_milli: int,
                surface: text,
                inventory: list(stack),
                active_actions: list(action)
              )
          )
        ),
      "InspectEntity" =>
        contract(
          record(name: text, position: position),
          record(
            tick: int,
            entity:
              record(
                name: text,
                type: text,
                unit_number: int,
                x_milli: int,
                y_milli: int,
                amount: int,
                direction: int,
                supports_direction: scalar("boolean"),
                rotatable: scalar("boolean"),
                minable: scalar("boolean"),
                status: text,
                has_pickup: scalar("boolean"),
                pickup_x_milli: int,
                pickup_y_milli: int,
                pickup_target: text,
                has_drop: scalar("boolean"),
                drop_x_milli: int,
                drop_y_milli: int,
                drop_target: text,
                inventory: list(stack),
                fuel: list(stack),
                input: list(stack),
                output: list(stack),
                modules: list(stack)
              )
          )
        ),
      "InspectResources" =>
        contract(
          record(item: text, radius: int),
          record(
            tick: int,
            resources: list(resource),
            truncated: scalar("boolean")
          )
        ),
      "InspectAction" => contract(record(id: int), record(tick: int, action: action)),
      "InspectSimulation" =>
        contract(
          record([]),
          record(
            tick: int,
            speed_milli: int,
            tick_paused: scalar("boolean"),
            connected_players: int,
            version: text
          )
        ),
      "DescribeEffect" =>
        contract(record(name: text), record(argument_json: text, result_json: text)),
      "InspectRecipe" =>
        contract(
          record(name: text),
          record(
            tick: int,
            recipe:
              record(
                name: text,
                enabled: scalar("boolean"),
                categories: list(text),
                time_milli: int,
                craftable: int,
                ingredients: list(record(name: text, type: text, amount_milli: int)),
                products:
                  list(
                    record(
                      name: text,
                      type: text,
                      min_milli: int,
                      max_milli: int,
                      probability_milli: int
                    )
                  )
              )
          )
        ),
      "Craft" => contract(record(recipe: text, count: int, timeout_ticks: int), receipt),
      "WalkTo" => contract(record(position: position, timeout_ticks: int), receipt),
      "Mine" =>
        contract(record(position: position, item: text, count: int, timeout_ticks: int), receipt),
      "Rotate" => contract(record(name: text, position: position, direction: text), receipt),
      "Build" => contract(record(position: position, item: text, direction: text), receipt),
      "Transfer" =>
        contract(
          record(
            position: position,
            entity: text,
            inventory: text,
            direction: text,
            item: text,
            count: int
          ),
          receipt
        ),
      "TransferQuality" =>
        contract(
          record(
            position: position,
            entity: text,
            inventory: text,
            direction: text,
            item: text,
            quality: text,
            count: int
          ),
          receipt
        ),
      "Wait" => contract(record(ticks: int), receipt),
      "Stop" => contract(record([]), receipt)
    }
    |> Map.merge(Effectorio.Eyg.Expansion.contracts())
    |> Map.merge(Effectorio.Eyg.Equipment.contracts())
    |> Map.merge(Effectorio.Eyg.Combat.contracts())
    |> Map.merge(Effectorio.Eyg.Memory.contracts())
  end

  # Irreversible console acknowledgement is never included in implicit grants.
  def default_effects,
    do: Map.keys(contracts()) -- ["ConfirmLuaConsole" | Effectorio.Eyg.Memory.effects()]

  def run(client, code, opts \\ []) do
    bot = Bot.validate_name!(Keyword.get(opts, :bot, "default"))

    raw_call =
      Keyword.get(opts, :call, fn
        :confirm_lua_console, _args ->
          case Keyword.get(opts, :confirm_lua_console) do
            confirm when is_function(confirm, 0) ->
              confirm.()

            _ ->
              {:ok,
               %{
                 "ok" => false,
                 "error" => %{
                   "code" => "confirmation_required",
                   "message" => "Explicit host consent is required"
                 }
               }}
          end

        method, args ->
          Bot.call(client, method, args, bot: bot)
      end)

    raw_await = Keyword.get(opts, :await, fn id -> Bot.await(client, id, 65_000, bot: bot) end)
    owner = self()
    receipt_ref = make_ref()

    emit = fn event ->
      send(owner, {:eyg_receipt, receipt_ref, event})
      if sink = Keyword.get(opts, :trace), do: sink.(event)
    end

    call = fn method, args ->
      # Record the attempt before calling the game: a handler can time out while
      # the request is in flight, before an acceptance receipt is available.
      if method in [:walk_to, :mine, :mine_object, :craft, :hand_craft, :attack],
        do: emit.(%{type: "action_submission", method: to_string(method)})

      result = raw_call.(method, args)

      if method not in [:inspect, :tick],
        do:
          emit.(%{
            type: "game_receipt",
            method: to_string(method),
            result: receipt_result(result)
          })

      result
    end

    await = fn id ->
      result = raw_await.(id)
      emit.(%{type: "action_receipt", action_id: id, result: receipt_result(result)})
      result
    end

    opts = Keyword.put(opts, :receipt_ref, receipt_ref)
    allowed = Keyword.get(opts, :effects, default_effects())

    unless Enum.all?(allowed, &Map.has_key?(contracts(), &1)),
      do: raise(ArgumentError, "unknown effect grant")

    context = Map.take(contracts(), allowed)

    result =
      Evaluator.run(
        code,
        context,
        fn effect, argument ->
          effect
          |> dispatch(argument, context, bot, call, await, opts)
          |> respawn_hint(Map.has_key?(context, "SpawnBot"))
        end,
        opts
      )

    finish_run(result, raw_call, opts)
  end

  # A dead actor needs to know, at the point it fails, whether this run may respawn
  # it: stale notes have claimed otherwise. Only the grant in this run decides.
  defp respawn_hint({:error, message}, granted) when is_binary(message) do
    if String.contains?(message, "no_character") do
      hint =
        if granted,
          do: " SpawnBot is granted in this run.",
          else: " SpawnBot is not granted in this run; respawn needs the operator."

      {:error, message <> hint}
    else
      {:error, message}
    end
  end

  defp respawn_hint(other, _granted), do: other

  defp dispatch(effect, argument, context, bot, call, await, opts) do
    cond do
      not Map.has_key?(context, effect) ->
        {:fatal, :unapproved_effect}

      effect in Effectorio.Eyg.Memory.effects() ->
        Effectorio.Eyg.Memory.handle(effect, argument, Keyword.get(opts, :memory_root))

      effect == "InspectBot" ->
        inspect_bot(call, bot)

      effect in ["InspectCombat", "Attack"] ->
        Effectorio.Eyg.Combat.handle(effect, argument, call, await)

      effect in ["InspectEquipment", "Equip"] ->
        Effectorio.Eyg.Equipment.handle(effect, argument, call)

      true ->
        handle(effect, argument, call, await)
    end
  end

  defp finish_run(result, raw_call, opts) do
    # Only host-side submissions can trigger cancellation. Evaluator requests alone
    # are not evidence that a permitted action reached the game.
    case result do
      {:error, _, trace} ->
        if unfinished_action?(trace) do
          cleanup =
            try do
              raw_call.(:stop, %{})
            catch
              kind, reason -> {kind, reason}
            end

          append_cleanup(result, cleanup, opts)
        else
          result
        end

      _ ->
        result
    end
  end

  defp unfinished_action?(trace) do
    Enum.reduce(trace, nil, fn
      %{type: "action_submission"}, _ ->
        :unconfirmed

      %{type: "game_receipt", method: method, result: %{response: %{"ok" => false}}}, pending
      when method in ["walk_to", "mine", "mine_object", "craft", "hand_craft", "attack"] and
             not is_nil(pending) ->
        nil

      %{
        type: "game_receipt",
        method: method,
        result: %{response: %{"ok" => true, "data" => %{"id" => id}}}
      },
      pending
      when method in ["walk_to", "mine", "mine_object", "craft", "hand_craft", "attack"] and
             not is_nil(pending) ->
        {:accepted, id}

      %{
        type: "action_receipt",
        action_id: id,
        result: %{response: %{"ok" => true, "data" => %{"id" => id, "status" => status}}}
      },
      {:accepted, id}
      when status in ["completed", "failed", "cancelled"] ->
        nil

      _, pending ->
        pending
    end) != nil
  end

  defp append_cleanup({tag, result, trace}, cleanup, opts) do
    event = %{type: "cleanup_stop", result: receipt_result(cleanup)}
    if sink = Keyword.get(opts, :trace), do: sink.(event)
    {tag, result, trace ++ [event]}
  end

  def handle("DescribeEffect", %{"name" => name}, _, _) do
    case Map.fetch(contracts(), name) do
      {:ok, schema} ->
        {:ok,
         %{
           "argument_json" => JSON.encode!(schema["argument"]),
           "result_json" => JSON.encode!(schema["result"])
         }}

      :error ->
        {:error, "Unknown effect"}
    end
  end

  def handle("ConfirmLuaConsole", %{"confirm" => true}, call, _) do
    with {:ok, response} <- invoke(call, :confirm_lua_console, %{"confirm" => true}) do
      if response["data"] == %{"confirmed" => true},
        do: {:ok, %{"confirmed" => true}},
        else: {:fatal, :invalid_confirmation_receipt}
    end
  end

  def handle("ConfirmLuaConsole", _, _, _), do: {:error, "confirm must be true"}

  def handle("Inspect", %{"radius" => radius}, call, _)
      when is_integer(radius) and radius in 0..64 do
    with {:ok, response} <- invoke(call, :inspect, %{"radius" => radius}) do
      data = response["data"]

      entities =
        collection(data["entities"])
        |> Enum.map(fn entity ->
          %{
            "name" => entity["name"],
            "x_milli" => round(entity["position"]["x"] * 1000),
            "y_milli" => round(entity["position"]["y"] * 1000),
            "amount" => entity["amount"] || 0,
            "output" => stacks(entity["output"])
          }
        end)

      {:ok,
       %{
         "tick" => response["tick"],
         "inventory" => stacks(data["inventory"]),
         "entities" => entities,
         "truncated" => data["truncated"] == true
       }}
    end
  end

  def handle("InspectBot", args, call, _) when args == %{}, do: inspect_bot(call, "default")

  def handle("InspectEntity", %{"name" => name, "position" => pos}, call, _) do
    with :ok <- item(name),
         {:ok, position} <- position(pos),
         {:ok, response} <-
           invoke(call, :inspect_entity, %{"name" => name, "position" => position}) do
      e = response["data"]

      {:ok,
       %{
         "tick" => response["tick"],
         "entity" => %{
           "name" => e["name"],
           "type" => e["type"],
           "unit_number" => e["unit_number"] || 0,
           "x_milli" => milli(e["position"]["x"]),
           "y_milli" => milli(e["position"]["y"]),
           "amount" => e["amount"] || 0,
           "direction" => e["direction"] || 0,
           "supports_direction" => e["supports_direction"] == true,
           "rotatable" => e["rotatable"] == true,
           "minable" => e["minable"] == true,
           "status" => e["status_name"] || "not_applicable",
           "has_pickup" => not is_nil(e["pickup_position"]),
           "pickup_x_milli" => coordinate(e["pickup_position"], "x"),
           "pickup_y_milli" => coordinate(e["pickup_position"], "y"),
           "pickup_target" => e["pickup_target"] || "",
           "has_drop" => not is_nil(e["drop_position"]),
           "drop_x_milli" => coordinate(e["drop_position"], "x"),
           "drop_y_milli" => coordinate(e["drop_position"], "y"),
           "drop_target" => e["drop_target"] || "",
           "inventory" => stacks(e["inventory"]),
           "fuel" => stacks(e["fuel"]),
           "input" => stacks(e["input"]),
           "output" => stacks(e["output"]),
           "modules" => stacks(e["modules"])
         }
       }}
    end
  end

  def handle("InspectResources", %{"item" => item, "radius" => radius}, call, _)
      when is_integer(radius) and radius in 0..64 do
    with :ok <- item(item),
         {:ok, response} <-
           invoke(call, :inspect_resources, %{"radius" => radius, "name" => item}) do
      resources =
        response["data"]["entities"]
        |> collection()
        |> Enum.filter(&(&1["type"] == "resource" and &1["name"] == item))
        |> Enum.map(fn e ->
          %{
            "name" => e["name"],
            "x_milli" => milli(e["position"]["x"]),
            "y_milli" => milli(e["position"]["y"]),
            "amount" => e["amount"]
          }
        end)

      {:ok,
       %{
         "tick" => response["tick"],
         "resources" => resources,
         "truncated" => response["data"]["truncated"] == true
       }}
    end
  end

  def handle("InspectAction", %{"id" => id}, call, _)
      when is_integer(id) and id in 1..2_147_483_647 do
    with {:ok, response} <- invoke(call, :action, %{"id" => id}) do
      {:ok, %{"tick" => response["tick"], "action" => action_summary(response["data"])}}
    end
  end

  def handle("InspectSimulation", args, call, _) when args == %{} do
    with {:ok, response} <- invoke(call, :inspect_simulation, %{}) do
      data = response["data"]

      {:ok,
       %{
         "tick" => response["tick"],
         "speed_milli" => milli(data["speed"]),
         "tick_paused" => data["tick_paused"],
         "connected_players" => data["connected_players"],
         "version" => data["version"]
       }}
    end
  end

  def handle("InspectRecipe", %{"name" => name}, call, _) do
    with :ok <- item(name),
         {:ok, response} <- invoke(call, :inspect_recipe, %{"name" => name}) do
      r = response["data"]

      ingredients =
        Enum.map(collection(r["ingredients"]), fn i ->
          %{
            "name" => i["name"],
            "type" => i["type"],
            "amount_milli" => milli(i["amount"])
          }
        end)

      products =
        Enum.map(collection(r["products"]), fn p ->
          %{
            "name" => p["name"],
            "type" => p["type"],
            "min_milli" => milli(p["amount"] || p["amount_min"] || 0),
            "max_milli" => milli(p["amount"] || p["amount_max"] || 0),
            "probability_milli" => milli(p["probability"] || 1)
          }
        end)

      {:ok,
       %{
         "tick" => response["tick"],
         "recipe" => %{
           "name" => r["name"],
           "enabled" => r["enabled"],
           "categories" => collection(r["categories"]),
           "time_milli" => milli(r["energy"]),
           "craftable" => r["craftable"],
           "ingredients" => ingredients,
           "products" => products
         }
       }}
    end
  end

  def handle("Craft", %{"recipe" => recipe, "count" => n, "timeout_ticks" => ticks}, call, await)
      when is_integer(n) and n in 1..100 do
    with :ok <- item(recipe),
         :ok <- ticks(ticks),
         {:ok, response} <-
           invoke(call, :craft, %{"recipe" => recipe, "count" => n, "timeout_ticks" => ticks}) do
      await_action(response, await)
    end
  end

  def handle("WalkTo", %{"position" => pos, "timeout_ticks" => ticks}, call, await) do
    with {:ok, position} <- position(pos),
         :ok <- ticks(ticks),
         {:ok, response} <-
           invoke(call, :walk_to, %{"position" => position, "timeout_ticks" => ticks}) do
      await_action(response, await)
    end
  end

  def handle(
        "Mine",
        %{"position" => pos, "item" => item, "count" => count, "timeout_ticks" => ticks},
        call,
        await
      ) do
    with {:ok, position} <- position(pos),
         :ok <- ticks(ticks),
         :ok <- count(count),
         :ok <- item(item),
         {:ok, response} <-
           invoke(call, :mine, %{
             "position" => position,
             "item" => item,
             "count" => count,
             "timeout_ticks" => ticks
           }) do
      await_action(response, await)
    end
  end

  def handle("Rotate", %{"name" => name, "position" => pos, "direction" => direction}, call, _) do
    with :ok <- item(name),
         {:ok, position} <- position(pos),
         true <- direction in ["north", "east", "south", "west"],
         {:ok, response} <-
           invoke(call, :rotate, %{
             "name" => name,
             "position" => position,
             "direction" => direction
           }) do
      receipt(response, 0)
    else
      false -> {:error, "direction must be north, east, south or west"}
      other -> other
    end
  end

  def handle("Build", %{"position" => pos, "item" => item, "direction" => direction}, call, _) do
    with {:ok, position} <- position(pos),
         :ok <- item(item),
         true <- direction in ["north", "east", "south", "west"],
         {:ok, response} <-
           invoke(call, :build, %{
             "position" => position,
             "item" => item,
             "direction" => direction
           }) do
      receipt(response, 1)
    else
      false -> {:error, "direction must be north, east, south or west"}
      other -> other
    end
  end

  def handle(
        effect,
        %{
          "position" => pos,
          "entity" => entity,
          "inventory" => inventory,
          "direction" => direction,
          "item" => item,
          "count" => count
        } = args,
        call,
        _
      )
      when effect in ["Transfer", "TransferQuality"] do
    with {:ok, method, selection} <- transfer_selection(effect, args),
         {:ok, position} <- position(pos),
         :ok <- count(count),
         :ok <- item(item),
         :ok <- item(entity),
         true <-
           inventory in [
             "fuel",
             "output",
             "input",
             "main",
             "ammo",
             "modules",
             "robots",
             "materials"
           ] and
             direction in ["take", "give"],
         {:ok, response} <-
           invoke(
             call,
             method,
             Map.merge(
               %{
                 "position" => position,
                 "entity" => entity,
                 "inventory" => inventory,
                 "direction" => direction,
                 "item" => item,
                 "count" => count
               },
               selection
             )
           ) do
      case response["data"] do
        %{"count" => moved} = data when is_integer(moved) and moved >= 1 and moved <= count ->
          if effect == "TransferQuality" and data["quality"] != selection["quality"],
            do: {:fatal, {:invalid_transfer_receipt, response}},
            else: receipt(response, moved)

        _ ->
          {:fatal, {:invalid_transfer_receipt, response}}
      end
    else
      false -> {:error, "invalid inventory or transfer direction"}
      other -> other
    end
  end

  def handle("Stop", args, call, _) when args == %{} do
    with {:ok, response} <- invoke(call, :stop, %{}), do: receipt(response, 0)
  end

  def handle("Wait", %{"ticks" => ticks}, call, _) do
    with :ok <- ticks(ticks), {:ok, response} <- invoke(call, :tick, %{}) do
      wait_until(call, response["tick"] + ticks, System.monotonic_time(:millisecond) + 65_000)
    end
  end

  def handle(effect, args, call, await) do
    case Effectorio.Eyg.Expansion.handle(effect, args, call, await) do
      :unsupported -> {:error, "invalid effect arguments"}
      other -> other
    end
  end

  defp inspect_bot(call, bot) do
    with {:ok, response} <- invoke(call, :inspect, %{"radius" => 0}) do
      data = response["data"]

      active =
        case data["active_action"] do
          nil -> []
          action -> [action_summary(action)]
        end

      {:ok,
       %{
         "tick" => response["tick"],
         "bot" => %{
           "id" => bot,
           "x_milli" => milli(data["position"]["x"]),
           "y_milli" => milli(data["position"]["y"]),
           "health_milli" => milli(data["health"]),
           "surface" => data["surface"],
           "inventory" => stacks(data["inventory"]),
           "active_actions" => active
         }
       }}
    end
  end

  defp wait_until(call, tick, deadline) do
    with {:ok, response} <- invoke(call, :tick, %{}) do
      cond do
        response["tick"] >= tick ->
          receipt(response, 0)

        System.monotonic_time(:millisecond) >= deadline ->
          {:fatal, :wait_timeout}

        true ->
          Process.sleep(100)
          wait_until(call, tick, deadline)
      end
    end
  end

  defp await_action(response, await) do
    id = response["data"]["id"]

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

  defp invoke(call, method, args) do
    case call.(method, args) do
      {:ok, %{"ok" => true} = response} -> {:ok, response}
      {:ok, %{"ok" => false, "error" => error}} -> {:error, String.slice(inspect(error), 0, 1000)}
      other -> {:fatal, {:game_outcome_unconfirmed, method, other}}
    end
  end

  defp receipt(response, count, action_id \\ 0),
    do: {:ok, %{"tick" => response["tick"], "count" => count, "action_id" => action_id}}

  defp receipt_result({:ok, response}), do: %{response: response}
  defp receipt_result(other), do: %{unconfirmed: inspect(other)}
  defp collection(value) when is_list(value), do: value
  defp collection(value) when value == %{} or is_nil(value), do: []
  defp stacks(value), do: Enum.map(collection(value), &Map.take(&1, ["name", "quality", "count"]))

  defp milli(value), do: round(value * 1000)
  defp coordinate(nil, _), do: 0
  defp coordinate(position, axis), do: milli(position[axis])

  defp action_summary(a) do
    pos = a["position"]
    error = a["error"] || %{}

    %{
      "id" => a["id"],
      "kind" => a["kind"],
      "status" => a["status"],
      "count" => a["count"] || 0,
      "started_tick" => a["started_tick"],
      "deadline_tick" => a["deadline_tick"],
      "finished_tick" => a["finished_tick"] || 0,
      "has_position" => not is_nil(pos),
      "x_milli" => if(pos, do: milli(pos["x"]), else: 0),
      "y_milli" => if(pos, do: milli(pos["y"]), else: 0),
      "error_code" => error["code"] || "",
      "error_message" => error["message"] || ""
    }
  end

  defp transfer_selection("Transfer", args) do
    if Map.has_key?(args, "quality"),
      do: {:error, "Transfer is normal-quality only; use TransferQuality"},
      else: {:ok, :transfer, %{}}
  end

  defp transfer_selection("TransferQuality", args) do
    with :ok <- item(args["quality"]),
         do: {:ok, :transfer_quality, %{"quality" => args["quality"]}}
  end

  defp position(%{"x2" => x, "y2" => y})
       when is_integer(x) and is_integer(y) and abs(x) <= 2_000_000 and abs(y) <= 2_000_000,
       do: {:ok, %{"x" => x / 2, "y" => y / 2}}

  defp position(_), do: {:error, "position requires bounded integer x2/y2 (half tiles)"}
  defp ticks(n) when is_integer(n) and n in 1..3600, do: :ok
  defp ticks(_), do: {:error, "ticks must be 1..3600"}
  defp count(n) when is_integer(n) and n in 1..1000, do: :ok
  defp count(_), do: {:error, "count must be 1..1000"}
  defp item(s) when is_binary(s) and byte_size(s) in 1..100, do: :ok
  defp item(_), do: {:error, "invalid item/entity name"}
end
