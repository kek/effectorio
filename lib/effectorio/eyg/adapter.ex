defmodule Effectorio.Eyg.Adapter do
  @moduledoc """
  Deterministic single-program gameplay boundary. Configuration belongs to the
  operator; requests cannot choose grants, endpoints, actors, paths or commands.
  No dependency installation, lifecycle operation or retry occurs here.
  """
  alias Effectorio.{Bot, Eyg, Rcon}

  @read_only_effects ~w(InspectCombat InspectEquipment DescribeEffect Inspect InspectBot
    InspectEntity InspectResources InspectAction InspectSimulation InspectRecipe InspectArea
    InspectTransport InspectWater InspectTechnology InspectMachine InspectProduction InspectMap InspectLogistics InspectFluids
    Wait
    ReadNotes)
  # Deliberately enumerated: adding a host effect never silently grants it here.
  @effects @read_only_effects ++ ~w(Attack Equip Craft WalkTo Mine Rotate Build Transfer
    TransferQuality Stop Research SetChestLimit BuildUnderground SetRecipe ConnectPower
    MineObject HandCraft SetBotRequests SetChestRequests PlaceGhost OrderDeconstruction
    SaveCheckpoint ProposeLesson)
  @source_limit 48_000

  def effects(config \\ %{}) do
    if Map.get(config, :allow_respawn) == true, do: @effects ++ ["SpawnBot"], else: @effects
  end

  def execute(request, config, runner \\ &live/3) do
    with :ok <- validate(request),
         :ok <- validate_config(config) do
      execute_program(request["program"], config, runner)
    else
      {:error, error} -> response(false, error, nil, nil, false)
    end
  end

  defp validate(%{"program" => program} = request)
       when map_size(request) == 1 and is_binary(program) and
              byte_size(program) in 1..@source_limit do
    if String.valid?(program), do: :ok, else: {:error, "program must be UTF-8"}
  end

  defp validate(_),
    do: {:error, "Expected only program: a nonempty UTF-8 string, at most 48000 bytes"}

  defp validate_config(config) do
    Bot.validate_name!(config.bot)

    if is_binary(config.host) and config.host != "" and is_integer(config.port) and
         config.port in 1..65_535 and is_binary(config.password) and config.password != "" and
         is_binary(config.artifact_root),
       do: :ok,
       else: {:error, "Invalid operator configuration"}
  rescue
    _ -> {:error, "Invalid operator configuration"}
  end

  defp execute_program(code, config, runner) do
    case prepare_artifacts(code, config) do
      {:ok, dir, file} -> run_program(code, config, runner, dir, file)
      {:error, error} -> response(false, error, nil, nil, false)
    end
  end

  defp prepare_artifacts(code, config) do
    # A fresh, private directory makes source and trace names host-owned, with no
    # model path interpolation. The root must be an operator-controlled directory.
    id = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    dir = Path.join(config.artifact_root, id)
    File.mkdir_p!(config.artifact_root)
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    File.write!(Path.join(dir, "program.eyg"), code, [:exclusive])
    {:ok, file} = File.open(Path.join(dir, "trace.jsonl"), [:write, :exclusive, :binary])
    {:ok, dir, file}
  rescue
    _ -> {:error, "Cannot prepare source/trace artifacts; no program effects dispatched"}
  end

  defp run_program(code, config, runner, dir, file) do
    trace = fn event ->
      :ok = IO.binwrite(file, JSON.encode!(event) <> "\n")
      :ok = :file.sync(file)
    end

    try do
      trace.(%{
        type: "start",
        source_sha256: Base.encode16(:crypto.hash(:sha256, code), case: :lower),
        bot: config.bot,
        effects: effects(config),
        timeout: 300_000,
        max_effects: 100
      })

      opts = [
        effects: effects(config),
        bot: config.bot,
        timeout: 300_000,
        max_effects: 100,
        trace: trace,
        memory_root: Map.get(config, :memory_root)
      ]

      result =
        case runner.(code, config, opts) do
          {:ok, %{"ok" => true, "value" => value}, _} ->
            success = not (is_map(value) and value["success"] == false)

            response(
              success,
              if(success, do: "", else: "Program reported failure"),
              value,
              dir,
              not success
            )

          {:ok, %{"ok" => false, "error" => error}, events} ->
            response(false, error, nil, dir, mutation_attempted?(events))

          {:error, {:connection_failed, reason}, []} ->
            message =
              case reason do
                :econnrefused ->
                  "RCON connection refused; check server and operator endpoint"

                :authentication_failed ->
                  "RCON authentication failed; check operator password"

                :timeout ->
                  "RCON connection/authentication timed out; check server and operator endpoint"

                _ ->
                  "RCON connection failed; check server, endpoint and credentials"
              end

            response(false, message <> "; no program effects dispatched", nil, dir, false)

          {:error, {:result_too_large, bytes, limit}, events} ->
            response(
              false,
              "result_too_large: the returned value is #{bytes} bytes; the limit is #{limit}. " <>
                "Return fewer fields or split read-only observations. Do not return raw " <>
                "tiles/entities/resources lists: filter them with !list_fold or return counts.",
              nil,
              dir,
              mutation_attempted?(events)
            )

          {:error, _, _} ->
            response(
              false,
              "Run stopped; inspect trace and world before further mutations",
              nil,
              dir,
              true
            )
        end

      trace.(%{type: "adapter_result", result: result})
      result
    rescue
      _ ->
        result =
          response(
            false,
            "Adapter failed; inspect artifacts and world before retrying",
            nil,
            dir,
            true
          )

        trace.(%{type: "adapter_result", result: result})
        result
    after
      File.close(file)
    end
  end

  defp mutation_attempted?(events) do
    Enum.any?(events, fn
      %{"type" => "effect-request", "effect" => effect} -> effect not in @read_only_effects
      %{type: type} when type in ["action_submission", "cleanup_stop"] -> true
      _ -> false
    end)
  end

  defp live(code, config, opts) do
    case Rcon.start(host: config.host, port: config.port, password: config.password) do
      {:ok, client} ->
        try do
          Eyg.run(client, code, opts)
        after
          Rcon.close(client)
        end

      {:error, reason} ->
        {:error, {:connection_failed, reason}, []}
    end
  end

  defp response(success, error, value, dir, recovery) do
    %{
      success: success,
      error: error,
      value: value,
      artifact_dir: dir,
      recovery_required: recovery
    }
  end
end
