defmodule Mix.Tasks.Effectorio.Eyg do
  use Mix.Task
  @shortdoc "Run a typed EYG program against the existing Factorio bot"
  alias Effectorio.{Bot, Eyg, Rcon}

  def run(args) do
    Mix.Task.run("app.start")

    {opts, args, invalid} =
      OptionParser.parse(args,
        strict: [
          timeout: :integer,
          max_effects: :integer,
          effects: :string,
          trace: :string,
          host: :string,
          port: :integer,
          bot: :string,
          confirm_achievements: :boolean
        ]
      )

    if invalid != [], do: Mix.raise("Unknown options: #{inspect(invalid)}")

    file =
      case args do
        [file] ->
          file

        _ ->
          Mix.raise(
            "Usage: mix effectorio.eyg [--bot NAME] [--effects Inspect,WalkTo,...] [--trace PATH] FILE.eyg"
          )
      end

    if (timeout = opts[:timeout]) && timeout not in 1..600_000,
      do: Mix.raise("--timeout must be 1..600000 milliseconds")

    if (max = opts[:max_effects]) && max not in 1..100,
      do: Mix.raise("--max-effects must be 1..100")

    bot =
      try do
        Bot.validate_name!(Keyword.get(opts, :bot, "default"))
      rescue
        e in ArgumentError -> Mix.raise("--#{Exception.message(e)}")
      end

    if opts[:confirm_achievements] &&
         "ConfirmLuaConsole" not in String.split(opts[:effects] || "", ",", trim: true),
       do: Mix.raise("--confirm-achievements requires an explicit ConfirmLuaConsole grant")

    code = File.read!(file)
    password = System.get_env("FACTORIO_RCON_PASSWORD") || Mix.raise("Set FACTORIO_RCON_PASSWORD")
    connection_opts = Keyword.merge(Keyword.take(opts, [:host, :port]), password: password)

    trace_path =
      opts[:trace] ||
        Path.join(System.tmp_dir!(), "factorio-eyg-#{System.system_time(:microsecond)}.jsonl")

    # Exclusive, private log: never overwrite earlier evidence or follow a leaf symlink.
    {:ok, trace_file} = File.open(trace_path, [:write, :exclusive, :binary])
    File.chmod!(trace_path, 0o600)
    Mix.shell().info("Trace: #{trace_path}")

    trace = fn event ->
      :ok = IO.binwrite(trace_file, JSON.encode!(event) <> "\n")
      :ok = :file.sync(trace_file)
    end

    run_opts =
      opts
      |> Keyword.take([:timeout, :max_effects])
      |> Keyword.put(:trace, trace)
      |> Keyword.put(:bot, bot)

    run_opts =
      if opts[:effects],
        do: Keyword.put(run_opts, :effects, String.split(opts[:effects], ",", trim: true)),
        else: run_opts

    run_opts =
      if opts[:confirm_achievements] do
        Keyword.put(run_opts, :confirm_lua_console, fn ->
          Mix.shell().info(
            "Explicit confirmation: Lua console commands permanently disable achievements for this save."
          )

          case Rcon.confirm_lua_console(connection_opts) do
            {:ok, true} -> {:ok, %{"ok" => true, "data" => %{"confirmed" => true}}}
            error -> error
          end
        end)
      else
        run_opts
      end

    trace.(%{
      type: "start",
      bot: bot,
      source_sha256: Base.encode16(:crypto.hash(:sha256, code), case: :lower),
      evaluator: evaluator_versions(),
      effects: Keyword.get(run_opts, :effects, Eyg.default_effects())
    })

    try do
      case Rcon.start_link(connection_opts) do
        {:ok, client} ->
          try do
            case Eyg.run(client, code, run_opts) do
              {:ok, %{"ok" => true, "value" => value}, _} ->
                Mix.shell().info(JSON.encode!(value))

                if is_map(value) and value["success"] == false,
                  do: Mix.raise("Scenario reported failure; inspect trace")

              {:ok, result, _} ->
                Mix.raise("EYG evaluation failed: #{inspect(result)}")

              {:error, reason, _} ->
                Mix.raise(
                  "EYG run stopped: #{inspect(reason)}; inspect trace and game state before retrying"
                )
            end
          after
            Rcon.close(client)
          end

        {:error, reason} ->
          Mix.raise("Connection failed: #{inspect(reason)}")
      end
    after
      File.close(trace_file)
    end
  end

  defp evaluator_versions do
    Map.new([:eyg_parser, :eyg_analysis, :eyg_interpreter], fn app ->
      {app, to_string(Application.spec(app, :vsn) || "unknown")}
    end)
  end
end
