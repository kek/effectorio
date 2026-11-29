defmodule Mix.Tasks.Effectorio.Factory do
  use Mix.Task
  alias Effectorio.Pi.Controller

  @shortdoc "Run the EYG-only Pi factory controller"

  @impl true
  def run(args) do
    opts =
      case OptionParser.parse(args, strict: [bot: :string, rounds: :integer, objective: :string]) do
        {opts, [], []} -> opts
        _ -> Mix.raise("Usage: mix effectorio.factory [--bot ID] [--rounds N] [--objective TEXT]")
      end

    Mix.Task.run("app.start")

    case Controller.start_link(opts) do
      {:ok, controller} -> run_console(controller)
      {:error, reason} -> Mix.raise("Could not start factory controller (#{inspect(reason)})")
    end
  end

  defp run_console(controller) do
    :ok = Controller.subscribe(controller)
    operator = self()
    reader = spawn(fn -> read_quit(operator) end)

    Mix.shell().info(
      "Pi factory controller. Type q then Enter to stop after the current Pi prompt settles."
    )

    try do
      follow(controller, %{})
    after
      Process.exit(reader, :kill)
      GenServer.stop(controller)
    end
  end

  defp read_quit(operator) do
    case IO.gets("") do
      line when is_binary(line) ->
        if String.trim(line) == "q",
          do: send(operator, :stop_factory),
          else: read_quit(operator)

      _ ->
        :ok
    end
  end

  defp follow(controller, previous) do
    receive do
      :stop_factory ->
        :ok = Controller.stop(controller)
        Mix.shell().info("Stopping after the current Pi prompt settles.")
        follow(controller, previous)

      {:factory_controller, ^controller, view} ->
        print_changes(view, previous)

        case view.state do
          :blocked -> Mix.raise("Factory controller stopped (#{inspect(view.reason)})")
          :complete -> Mix.shell().info("Completed #{view.completed_rounds} factory rounds.")
          :stopped -> Mix.shell().info("Factory controller stopped.")
          _ -> follow(controller, view)
        end
    end
  end

  defp print_changes(view, previous) do
    if view.bot != Map.get(previous, :bot), do: Mix.shell().info("Assigned bot #{view.bot}")

    if view.prompt_count > Map.get(previous, :prompt_count, 0) do
      Mix.shell().info("Round #{view.round}, Pi prompt #{view.prompt_count}")
    end

    if view.current_tool && view.current_tool != Map.get(previous, :current_tool) do
      Mix.shell().info(view.current_tool.purpose || "Running an EYG program")
    end

    if view.last_tool && view.last_tool != Map.get(previous, :last_tool) do
      result = if view.last_tool.success, do: "EYG completed", else: "EYG returned an error"

      Mix.shell().info(
        Enum.join(Enum.reject([result, view.last_tool.artifact_dir], &is_nil/1), " · ")
      )
    end

    if view.last_report && view.last_report != Map.get(previous, :last_report) do
      Mix.shell().info(view.last_report)
    end
  end
end
