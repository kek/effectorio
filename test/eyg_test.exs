defmodule Effectorio.EygTest do
  use ExUnit.Case, async: true
  alias Effectorio.{Eyg, Eyg.Evaluator}

  defp options(extra), do: Keyword.merge([timeout: 5000], extra)
  defp ok(data, tick \\ 1), do: {:ok, %{"ok" => true, "tick" => tick, "data" => data}}

  # Bypass parsing and type checking to exercise the host's own grant boundary:
  # the scripted evaluation process requests effects directly.
  defp scripted(requests) do
    fn owner ->
      for {effect, argument} <- requests do
        send(owner, {self(), :effect, effect, argument})

        receive do
          {:resume, _} -> :ok
        end
      end

      send(owner, {self(), :done, {:integer, 1}})
    end
  end

  defp position_argument do
    {:record,
     %{
       "position" => {:record, %{"x2" => {:integer, 0}, "y2" => {:integer, 0}}},
       "timeout_ticks" => {:integer, 60}
     }}
  end

  defp world(count \\ 41) do
    %{
      "inventory" => %{},
      "entities" => [
        %{
          "name" => "stone-furnace",
          "position" => %{"x" => 29, "y" => -40},
          "output" => [%{"name" => "iron-plate", "quality" => "normal", "count" => count}]
        }
      ],
      "truncated" => false
    }
  end

  test "a dead actor is told whether this run may respawn it" do
    call = fn :inspect, %{"radius" => 0} ->
      {:ok,
       %{
         "ok" => false,
         "tick" => 1,
         "error" => %{"code" => "no_character", "message" => "Spawn the bot first"}
       }}
    end

    code =
      ~s|match perform InspectBot({}) {Ok(s)->{{error:""}} Error(e)->{{error:e}}}|

    for {effects, hint} <- [
          {~w(InspectBot SpawnBot), "SpawnBot is granted in this run."},
          {~w(InspectBot), "SpawnBot is not granted in this run; respawn needs the operator."}
        ] do
      assert {:ok, %{"ok" => true, "value" => %{"error" => error}}, _} =
               Eyg.run(nil, code, options(call: call, effects: effects))

      assert error =~ "no_character"
      assert String.ends_with?(error, hint)
    end
  end

  test "read-only grant rejects mutation before calling the game (including cleanup)" do
    assert {:ok, %{"ok" => false, "error" => error}, _} =
             Eyg.run(
               nil,
               "perform Mine({position: {x2: 0, y2: 0}, item: \"coal\", count: 1, timeout_ticks: 60})",
               options(
                 effects: ["Inspect"],
                 call: fn _, _ -> flunk("game must not be called") end
               )
             )

    assert error =~ "type check"
  end

  for effect <- ["WalkTo", "Mine"] do
    test "an unapproved #{effect} evaluator request cannot mutate a read-only run during cleanup" do
      owner = self()

      assert {:error, :unapproved_effect, trace} =
               Eyg.run(nil, "1",
                 test_evaluator: scripted([{unquote(effect), {:record, %{}}}]),
                 effects: ["Inspect"],
                 call: fn method, _ ->
                   send(owner, {:game_called, method})
                   ok(%{})
                 end
               )

      refute_received {:game_called, _}
      refute Enum.any?(trace, &match?(%{type: "cleanup_stop"}, &1))
    end
  end

  test "a completed action cannot justify cleanup for a later unapproved request" do
    owner = self()

    assert {:error, :unapproved_effect, trace} =
             Eyg.run(nil, "1",
               test_evaluator:
                 scripted([{"WalkTo", position_argument()}, {"Mine", {:record, %{}}}]),
               effects: ["WalkTo"],
               call: fn method, _ ->
                 send(owner, {:game_called, method})
                 ok(%{"id" => 7})
               end,
               await: fn 7 -> ok(%{"id" => 7, "status" => "completed"}) end
             )

    assert_received {:game_called, :walk_to}
    refute_received {:game_called, _}
    refute Enum.any?(trace, &match?(%{type: "cleanup_stop"}, &1))
  end

  test "inspection normalizes empty collections and fractional world positions" do
    call = fn :inspect, %{"radius" => 5} -> ok(world()) end

    assert {:ok, %{"ok" => true, "value" => %{"inventory" => [], "entities" => [entity]}}, _} =
             Eyg.run(
               nil,
               "match perform Inspect({radius: 5}) { Ok(x) -> {x} Error(_) -> {{tick: 0, inventory: [], entities: [], truncated: True({})}} }",
               options(call: call)
             )

    assert entity["amount"] == 0
    assert entity["x_milli"] == 29_000
    assert entity["output"] == [%{"name" => "iron-plate", "quality" => "normal", "count" => 41}]
  end

  test "mining converts half tiles, waits for completion and retains acceptance and terminal receipts" do
    call = fn :mine, %{"position" => %{"x" => 45.5, "y" => 17.5}, "count" => 12} ->
      ok(%{"id" => 7})
    end

    await = fn 7 -> ok(%{"id" => 7, "status" => "completed", "count" => 12}, 90) end

    code =
      "match perform Mine({position: {x2: 91, y2: 35}, item: \"coal\", count: 12, timeout_ticks: 600}) { Ok(x) -> {x.count} Error(_) -> {0} }"

    assert {:ok, %{"ok" => true, "value" => 12}, trace} =
             Eyg.run(nil, code, options(call: call, await: await))

    assert Enum.any?(trace, &match?(%{type: "game_receipt", method: "mine"}, &1))
    assert Enum.any?(trace, &match?(%{type: "action_receipt", action_id: 7}, &1))
  end

  test "unknown mutation acceptance is fatal even if program handles Error; never resubmits" do
    {:ok, calls} = Agent.start_link(fn -> [] end)
    on_exit(fn -> if Process.alive?(calls), do: Agent.stop(calls) end)

    call = fn method, _ ->
      Agent.update(calls, &[method | &1])
      if method == :walk_to, do: {:error, {:unknown_outcome, :closed}}, else: ok(%{})
    end

    code =
      "match perform WalkTo({position: {x2: 0, y2: 0}, timeout_ticks: 60}) { Ok(_) -> {1} Error(_) -> {let _ = perform Stop({})\n2} }"

    assert {:error, {:game_outcome_unconfirmed, :walk_to, _}, trace} =
             Eyg.run(nil, code, options(call: call))

    assert Agent.get(calls, &Enum.reverse/1) == [:walk_to, :stop]
    assert List.last(trace).type == "cleanup_stop"
    assert Enum.count(trace, &match?(%{"type" => "effect-request"}, &1)) == 1
  end

  test "handler timeout retains action ID and cancels once" do
    call = fn
      :walk_to, _ -> ok(%{"id" => 9})
      :stop, _ -> ok(%{})
    end

    await = fn 9 -> Process.sleep(5000) end

    assert {:error, :handler_timeout, trace} =
             Eyg.run(
               nil,
               "perform WalkTo({position: {x2: 0, y2: 0}, timeout_ticks: 60})",
               # The 5s handler exceeds the deadline; this tests handler timeout.
               options(call: call, await: await, timeout: 1500)
             )

    assert Enum.any?(
             trace,
             &match?(%{type: "game_receipt", result: %{response: %{"data" => %{"id" => 9}}}}, &1)
           )

    assert List.last(trace).type == "cleanup_stop"
  end

  test "submission timeout still cancels when no acceptance receipt is available" do
    owner = self()

    call = fn
      :walk_to, _ ->
        send(owner, {:game_called, :walk_to})
        Process.sleep(5000)

      :stop, _ ->
        send(owner, {:game_called, :stop})
        ok(%{})
    end

    assert {:error, :handler_timeout, trace} =
             Eyg.run(
               nil,
               "perform WalkTo({position: {x2: 0, y2: 0}, timeout_ticks: 60})",
               options(call: call, timeout: 1000)
             )

    assert_received {:game_called, :walk_to}
    assert_received {:game_called, :stop}
    refute_received {:game_called, _}
    assert Enum.any?(trace, &match?(%{type: "action_submission", method: "walk_to"}, &1))
    refute Enum.any?(trace, &match?(%{type: "game_receipt", method: "walk_to"}, &1))
    assert List.last(trace).type == "cleanup_stop"
  end

  test "a terminal receipt for a different action cannot confirm completion" do
    call = fn
      :walk_to, _ -> ok(%{"id" => 9})
      :stop, _ -> ok(%{})
    end

    await = fn 9 -> ok(%{"id" => 10, "status" => "completed"}) end

    assert {:error, {:action_unconfirmed, 9, _}, trace} =
             Eyg.run(
               nil,
               "perform WalkTo({position: {x2: 0, y2: 0}, timeout_ticks: 60})",
               options(call: call, await: await)
             )

    assert List.last(trace).type == "cleanup_stop"
  end

  test "invalid resource bounds are ordinary errors before any game request" do
    assert {:error, _} =
             Eyg.handle(
               "Mine",
               %{
                 "position" => %{"x2" => 0, "y2" => 0},
                 "item" => "coal",
                 "count" => 1001,
                 "timeout_ticks" => 60
               },
               fn _, _ -> flunk("no call") end,
               nil
             )

    assert {:error, _} =
             Eyg.handle(
               "WalkTo",
               %{"position" => %{"x2" => 0.5, "y2" => 0}, "timeout_ticks" => 60},
               fn _, _ -> flunk("no call") end,
               nil
             )
  end

  test "build passes named cardinal directions to the mod" do
    call = fn :build, %{"direction" => "east", "position" => %{"x" => 0.5, "y" => 0.5}} ->
      ok(%{})
    end

    assert {:ok, %{"count" => 1}} =
             Eyg.handle(
               "Build",
               %{
                 "position" => %{"x2" => 1, "y2" => 1},
                 "item" => "stone-furnace",
                 "direction" => "east"
               },
               call,
               nil
             )
  end

  for initial_output <- [0, 41, 100] do
    test "production selects available coal and drains a furnace holding #{initial_output} plates" do
      initial_output = unquote(initial_output)

      {:ok, state} =
        Agent.start_link(fn ->
          %{
            calls: [],
            inspections: 0,
            tick: 0,
            plates: initial_output,
            fueled: 0,
            produced: false
          }
        end)

      on_exit(fn -> if Process.alive?(state), do: Agent.stop(state) end)

      call = fn method, args ->
        Agent.get_and_update(state, fn state ->
          state = %{state | calls: state.calls ++ [{method, args}], tick: state.tick + 60}

          case method do
            method when method in [:inspect, :inspect_resources, :tick] ->
              cond do
                state.inspections == 0 ->
                  coal = %{
                    "inventory" => %{},
                    "entities" => [
                      %{
                        "name" => "coal",
                        "amount" => 3,
                        "position" => %{"x" => 45.5, "y" => 17.5}
                      },
                      %{
                        "name" => "coal",
                        "amount" => 200,
                        "position" => %{"x" => 47.5, "y" => 17.5}
                      }
                    ],
                    "truncated" => false
                  }

                  {ok(coal, state.tick), %{state | inspections: 1}}

                state.fueled == 2 and not state.produced ->
                  # The game only produces once output space and fuel exist.
                  assert state.plates < 100
                  state = %{state | plates: state.plates + 1, produced: true}
                  {ok(world(state.plates), state.tick), state}

                true ->
                  {ok(world(state.plates), state.tick), state}
              end

            method when method in [:walk_to, :mine] ->
              {ok(%{"id" => length(state.calls)}), state}

            :transfer ->
              if args["direction"] == "take" do
                assert args["item"] == "iron-plate"
                assert args["inventory"] == "output"
                assert args["count"] == state.plates
                {ok(%{"count" => args["count"]}), %{state | plates: 0}}
              else
                assert args["item"] == "coal" and args["count"] == 5
                {ok(%{"count" => 5}), %{state | fueled: state.fueled + 1}}
              end
          end
        end)
      end

      await = fn id -> ok(%{"id" => id, "status" => "completed", "count" => 12}) end
      code = File.read!(Path.expand("../scenarios/production.eyg", __DIR__))

      assert {:ok, %{"ok" => true, "value" => %{"success" => true, "before" => 0, "after" => 1}},
              trace} =
               Eyg.run(nil, code, options(call: call, await: await))

      calls = Agent.get(state, & &1.calls)
      assert [{:mine, mine}] = Enum.filter(calls, fn {method, _} -> method == :mine end)
      assert mine["position"] == %{"x" => 47.5, "y" => 17.5}
      assert mine["count"] == 12

      collected = for {:transfer, %{"direction" => "take"} = args} <- calls, do: args["count"]
      assert collected == if(initial_output > 0, do: [initial_output], else: [])
      assert length(trace) < 100
    end
  end

  test "production reports exhausted nearby coal without attempting mining or fueling" do
    owner = self()

    call = fn method, _ ->
      send(owner, {:game_called, method})

      case method do
        :walk_to -> ok(%{"id" => 1})
        :inspect -> ok(%{"inventory" => %{}, "entities" => %{}, "truncated" => false})
      end
    end

    code = File.read!(Path.expand("../scenarios/production.eyg", __DIR__))

    assert {:ok, %{"value" => %{"success" => false, "error" => error}}, _} =
             Eyg.run(
               nil,
               code,
               options(call: call, await: fn 1 -> ok(%{"id" => 1, "status" => "completed"}) end)
             )

    assert error =~ "No observed coal tile"
    assert_received {:game_called, :walk_to}
    assert_received {:game_called, :inspect}
    refute_received {:game_called, _}
  end

  test "host deadline stops evaluation stuck in pure computation" do
    started = System.monotonic_time(:millisecond)
    loop = "let loop = !fix((self, x) -> { self(!int_add(x, 1)) })\nloop(0)"

    assert {:error, :run_timeout, []} =
             Evaluator.run(loop, %{}, fn _, _ -> flunk("no handler") end, timeout: 100)

    assert System.monotonic_time(:millisecond) - started < 2000
  end
end
